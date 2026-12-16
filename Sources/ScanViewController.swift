import UIKit
import RoomPlan
import ARKit

/// Ecrã de captura. Usa uma única sessão AR contínua para todas as divisões,
/// de modo que todas ficam no mesmo sistema de coordenadas (modelo global).
final class ScanViewController: UIViewController, RoomCaptureViewDelegate {

    private var roomCaptureView: RoomCaptureView!
    private var capturedRooms: [CapturedRoom] = []
    private var meshAnchors: [UUID: ARMeshAnchor] = [:]
    private var didStart = false
    private var isScanning = false

    private let finishButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)

    // MARK: - Ciclo de vida

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        roomCaptureView = RoomCaptureView(frame: view.bounds)
        roomCaptureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        roomCaptureView.delegate = self
        view.addSubview(roomCaptureView)

        setupOverlay()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
        if !didStart {
            didStart = true
            startRoom()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Interface

    private func setupOverlay() {
        var finishConfig = UIButton.Configuration.filled()
        finishConfig.title = "Terminar divisão"
        finishConfig.cornerStyle = .capsule
        finishConfig.buttonSize = .large
        finishButton.configuration = finishConfig
        finishButton.addTarget(self, action: #selector(finishRoomTapped), for: .touchUpInside)

        var cancelConfig = UIButton.Configuration.gray()
        cancelConfig.title = "Cancelar"
        cancelConfig.cornerStyle = .capsule
        cancelButton.configuration = cancelConfig
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        statusLabel.textColor = .white
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        statusLabel.layer.cornerRadius = 10
        statusLabel.clipsToBounds = true

        spinner.color = .white
        spinner.hidesWhenStopped = true

        [finishButton, cancelButton, statusLabel, spinner].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),

            finishButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            finishButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            cancelButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            cancelButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func setStatus(_ text: String) {
        statusLabel.text = "  \(text)  "
    }

    // MARK: - Captura

    private func startRoom() {
        let configuration = RoomCaptureSession.Configuration()
        roomCaptureView.captureSession.run(configuration: configuration)
        isScanning = true
        finishButton.isEnabled = true
        setStatus("Divisão \(capturedRooms.count + 1) — a digitalizar")
    }

    @objc private func finishRoomTapped() {
        guard isScanning else { return }
        isScanning = false
        finishButton.isEnabled = false
        collectMeshAnchors()
        // Mantém a sessão AR ativa para a divisão seguinte ficar alinhada com as anteriores.
        roomCaptureView.captureSession.stop(pauseARSession: false)
        setStatus("A processar divisão \(capturedRooms.count + 1)…")
    }

    private func collectMeshAnchors() {
        let anchors = roomCaptureView.captureSession.arSession.currentFrame?.anchors ?? []
        for case let mesh as ARMeshAnchor in anchors {
            meshAnchors[mesh.identifier] = mesh
        }
    }

    @objc private func cancelTapped() {
        let alert = UIAlertController(title: "Cancelar levantamento?",
                                      message: "As divisões já digitalizadas serão perdidas.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Continuar a digitalizar", style: .cancel))
        alert.addAction(UIAlertAction(title: "Descartar", style: .destructive) { [weak self] _ in
            guard let self else { return }
            if self.isScanning { self.roomCaptureView.captureSession.stop() }
            self.roomCaptureView.captureSession.arSession.pause()
            self.navigationController?.popViewController(animated: true)
        })
        present(alert, animated: true)
    }

    // MARK: - RoomCaptureViewDelegate

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        return true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        if let error {
            showError("Não foi possível processar a divisão: \(error.localizedDescription)") { [weak self] in
                self?.startRoom()
            }
            return
        }
        capturedRooms.append(processedResult)
        askNextStep()
    }

    private func askNextStep() {
        let n = capturedRooms.count
        setStatus("\(n) divisão(ões) guardada(s)")
        let alert = UIAlertController(
            title: "Divisão \(n) guardada",
            message: "Para continuar, caminhe até à próxima divisão sem tapar a câmara e toque em \"Próxima divisão\". O alinhamento entre divisões depende disso.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Próxima divisão", style: .default) { [weak self] _ in
            self?.startRoom()
        })
        alert.addAction(UIAlertAction(title: "Repetir esta divisão", style: .destructive) { [weak self] _ in
            self?.capturedRooms.removeLast()
            self?.startRoom()
        })
        alert.addAction(UIAlertAction(title: "Concluir levantamento", style: .default) { [weak self] _ in
            self?.finishSurvey()
        })
        present(alert, animated: true)
    }

    // MARK: - Exportação

    private func finishSurvey() {
        collectMeshAnchors()
        roomCaptureView.captureSession.arSession.pause()
        finishButton.isEnabled = false
        cancelButton.isEnabled = false
        spinner.startAnimating()
        setStatus("A juntar divisões e a gerar a planta…")

        let rooms = capturedRooms
        let meshes = Array(meshAnchors.values)

        Task { @MainActor in
            do {
                let result = try await SurveyExporter.export(rooms: rooms, meshAnchors: meshes)
                self.spinner.stopAnimating()
                self.setStatus(result.summary)
                self.share(result)
            } catch {
                self.spinner.stopAnimating()
                self.showError("Erro ao exportar: \(error.localizedDescription)", then: nil)
            }
        }
    }

    private func share(_ result: ExportResult) {
        let activity = UIActivityViewController(activityItems: result.shareItems, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = view
        activity.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
        activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
            let done = UIAlertController(
                title: "Levantamento guardado",
                message: "Os ficheiros estão em Ficheiros › No meu iPhone › Levantamento LiDAR › \(result.folder.lastPathComponent).",
                preferredStyle: .alert)
            done.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                self?.navigationController?.popViewController(animated: true)
            })
            self?.present(done, animated: true)
        }
        present(activity, animated: true)
    }

    private func showError(_ message: String, then action: (() -> Void)?) {
        let alert = UIAlertController(title: "Atenção", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in action?() })
        present(alert, animated: true)
    }
}
