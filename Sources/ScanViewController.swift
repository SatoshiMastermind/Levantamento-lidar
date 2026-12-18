import UIKit
import RoomPlan
import ARKit

/// Levantamento completo: todas as divisões numa só passagem.
/// - O RoomPlan reconhece paredes, portas e janelas de cada divisão.
/// - Em simultâneo, a mesma sessão AR alimenta a nuvem de pontos ancorada (deriva corrigida no fim).
/// - No fim: fecho de volta, junção das divisões e editor (portas + medidas mestras).
final class ScanViewController: UIViewController, RoomCaptureViewDelegate {

    private var roomCaptureView: RoomCaptureView!
    private var capturedRooms: [CapturedRoom] = []
    private var didStart = false
    private var isScanning = false
    private var finishing = false

    // Nuvem simultânea
    private var folder: URL?
    private var cloud: AnchoredCloud?
    private let queue = DispatchQueue(label: "pt.levantamento.completo", qos: .userInitiated)
    private var pollTimer: Timer?
    private var busy = false
    private var framesSeen = 0
    private var framesWithDepth = 0
    private var lastWarning: String?

    private let finishButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let cloudLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)

    private var arSession: ARSession { roomCaptureView.captureSession.arSession }

    // MARK: - Ciclo de vida

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        roomCaptureView = RoomCaptureView(frame: view.bounds)
        roomCaptureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        roomCaptureView.delegate = self
        view.addSubview(roomCaptureView)

        if let f = try? SurveyFolders.newFolder(prefix: "Levantamento") {
            let photos = f.appendingPathComponent("fotos", isDirectory: true)
            try? FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
            folder = f
            let c = AnchoredCloud(photoFolder: photos)
            c.requestAnchor = { [weak self] anchor in
                DispatchQueue.main.async { self?.arSession.add(anchor: anchor) }
            }
            cloud = c
        }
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
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.poll() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { pollTimer?.invalidate() }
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

        for l in [statusLabel, cloudLabel] {
            l.textColor = .white
            l.textAlignment = .center
            l.numberOfLines = 0
            l.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            l.layer.cornerRadius = 10
            l.clipsToBounds = true
        }
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        cloudLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)

        spinner.color = .white
        spinner.hidesWhenStopped = true

        [finishButton, cancelButton, statusLabel, cloudLabel, spinner].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            cloudLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 6),
            cloudLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            cloudLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            cancelButton.topAnchor.constraint(equalTo: cloudLabel.bottomAnchor, constant: 8),
            cancelButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            finishButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            finishButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func setStatus(_ text: String) { statusLabel.text = "  \(text)  " }

    // MARK: - Nuvem em simultâneo (lê os frames da sessão do RoomPlan)

    private func poll() {
        guard !finishing, !busy, let cloud, let frame = arSession.currentFrame else { return }
        framesSeen += 1
        if frame.sceneDepth != nil { framesWithDepth += 1 }
        busy = true
        let tracking = frame.camera.trackingState
        queue.async { [weak self] in
            cloud.process(frame)
            let stats = cloud.stats
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.updateCloudLabel(stats: stats, tracking: tracking)
            }
        }
    }

    private var depthAvailable: Bool { framesWithDepth > 0 }

    private func updateCloudLabel(stats: AnchoredCloud.Stats, tracking: ARCamera.TrackingState) {
        if framesSeen > 30 && framesWithDepth == 0 {
            cloudLabel.text = "  Nuvem: profundidade LiDAR indisponível em simultâneo — faça também o modo Nuvem HD  "
            cloudLabel.textColor = .systemOrange
            return
        }
        let warning = captureWarning(tracking: tracking, stats: stats)
        var text = "  Nuvem: \(formatCount(stats.points)) pts • \(stats.keyframes) âncoras • \(stats.photos) fotos  "
        if let w = warning { text += "\n  ⚠︎ \(w)  " }
        cloudLabel.text = text
        cloudLabel.textColor = warning == nil ? .white : .systemYellow
    }

    // MARK: - Divisões

    private func startRoom() {
        roomCaptureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        isScanning = true
        finishButton.isEnabled = true
        setStatus("Divisão \(capturedRooms.count + 1) — a digitalizar")
    }

    @objc private func finishRoomTapped() {
        guard isScanning else { return }
        isScanning = false
        finishButton.isEnabled = false
        roomCaptureView.captureSession.stop(pauseARSession: false)
        setStatus("A processar divisão \(capturedRooms.count + 1)…")
    }

    @objc private func cancelTapped() {
        let alert = UIAlertController(title: "Cancelar levantamento?",
                                      message: "As divisões já digitalizadas serão perdidas.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Continuar a digitalizar", style: .cancel))
        alert.addAction(UIAlertAction(title: "Descartar", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.finishing = true
            self.pollTimer?.invalidate()
            if self.isScanning { self.roomCaptureView.captureSession.stop() }
            self.arSession.pause()
            if let f = self.folder { try? FileManager.default.removeItem(at: f) }
            self.navigationController?.popViewController(animated: true)
        })
        present(alert, animated: true)
    }

    // MARK: - RoomCaptureViewDelegate

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool { true }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        if let error {
            showMessage("Não foi possível processar a divisão: \(error.localizedDescription)") { [weak self] in
                self?.startRoom()
            }
            return
        }
        capturedRooms.append(processedResult)
        askNextStep()
    }

    private func askNextStep() {
        let n = capturedRooms.count
        setStatus("\(n) divisão(ões) guardada(s) — a nuvem continua a gravar")
        let alert = UIAlertController(
            title: "Divisão \(n) guardada",
            message: "Caminhe até à próxima divisão sem tapar a câmara (a nuvem continua a gravar o percurso) e toque em \"Próxima divisão\".",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Próxima divisão", style: .default) { [weak self] _ in self?.startRoom() })
        alert.addAction(UIAlertAction(title: "Repetir esta divisão", style: .destructive) { [weak self] _ in
            self?.capturedRooms.removeLast()
            self?.startRoom()
        })
        alert.addAction(UIAlertAction(title: "Concluir levantamento", style: .default) { [weak self] _ in self?.askLoopClosure() })
        present(alert, animated: true)
    }

    // MARK: - Fecho de volta e fim

    private func askLoopClosure() {
        let alert = UIAlertController(
            title: "Fechar a volta",
            message: "Para corrigir a deriva, volte ao ponto onde começou o levantamento e aponte para a mesma zona. Quando lá estiver, toque em \"Estou no início\".",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Estou no início", style: .default) { [weak self] _ in self?.countdown(5) })
        alert.addAction(UIAlertAction(title: "Concluir sem fechar", style: .destructive) { [weak self] _ in self?.finishSurvey(loopClosed: false) })
        present(alert, animated: true)
    }

    private func countdown(_ n: Int) {
        if n <= 0 { finishSurvey(loopClosed: true); return }
        setStatus("A fechar a volta… mantenha o telemóvel apontado (\(n))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.countdown(n - 1) }
    }

    private func finishSurvey(loopClosed: Bool) {
        finishing = true
        pollTimer?.invalidate()
        let anchors = arSession.currentFrame?.anchors ?? []
        let meshes = anchors.compactMap { $0 as? ARMeshAnchor }
        arSession.pause()
        finishButton.isEnabled = false
        cancelButton.isEnabled = false
        spinner.startAnimating()
        setStatus("A juntar as divisões…")

        let rooms = capturedRooms
        let depth = depthAvailable
        Task { @MainActor in
            let built = await SurveyExporter.buildPlan(rooms: rooms)
            self.spinner.stopAnimating()
            guard let folder = self.folder else {
                self.showMessage("Não foi possível criar a pasta do levantamento.", then: nil)
                return
            }
            let editor = PlanEditorViewController(built: built, folder: folder, cloud: depth ? self.cloud : nil,
                                                  anchors: anchors, meshes: meshes,
                                                  loopClosed: loopClosed, depthAvailable: depth)
            self.navigationController?.pushViewController(editor, animated: true)
        }
    }

    private func showMessage(_ message: String, then action: (() -> Void)?) {
        let alert = UIAlertController(title: "Atenção", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in action?() })
        present(alert, animated: true)
    }
}
