import UIKit
import ARKit
import RealityKit

/// Modo "Nuvem de pontos HD": usa diretamente o sensor LiDAR (profundidade + malha classificada)
/// sem a simplificação do RoomPlan. Ideal para máxima fidelidade e para o desenho fino da planta.
final class PointCloudViewController: UIViewController {

    private var arView: ARView!
    private var handler: LiDARSessionHandler?
    private var folder: URL?
    private let queue = DispatchQueue(label: "pt.levantamento.nuvem", qos: .userInitiated)
    private var uiTimer: Timer?
    private var paused = false

    private let statusLabel = UILabel()
    private let trackingLabel = UILabel()
    private let pauseButton = UIButton(type: .system)
    private let finishButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        if let f = try? SurveyFolders.newFolder(prefix: "NuvemHD") {
            let photos = f.appendingPathComponent("fotos", isDirectory: true)
            if (try? FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)) != nil {
                folder = f
                handler = LiDARSessionHandler(accumulator: PointCloudAccumulator(voxelSize: 0.02, photoFolder: photos))
            }
        }

        arView = ARView(frame: view.bounds, cameraMode: .ar, automaticallyConfigureSession: false)
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.debugOptions.insert(.showSceneUnderstanding)   // mostra a malha a ser construída
        view.addSubview(arView)

        if let handler {
            handler.onTrackingMessage = { [weak self] msg in
                DispatchQueue.main.async {
                    self?.trackingLabel.isHidden = (msg == nil)
                    self?.trackingLabel.text = msg.map { "  \($0)  " }
                }
            }
            handler.onError = { [weak self] err in
                DispatchQueue.main.async { self?.showMessage("Erro do LiDAR: \(err.localizedDescription)", then: nil) }
            }
            arView.session.delegate = handler
            arView.session.delegateQueue = queue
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
        guard handler != nil else {
            showMessage("Não foi possível criar a pasta do levantamento.") { [weak self] in
                self?.navigationController?.popViewController(animated: true)
            }
            return
        }
        if uiTimer == nil { startSession() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func startSession() {
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])

        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshStats()
        }
    }

    // MARK: - Interface

    private func setupOverlay() {
        for l in [statusLabel, trackingLabel] {
            l.textColor = .white
            l.textAlignment = .center
            l.numberOfLines = 0
            l.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            l.layer.cornerRadius = 10
            l.clipsToBounds = true
        }
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        trackingLabel.font = .preferredFont(forTextStyle: .subheadline)
        trackingLabel.textColor = .systemYellow
        trackingLabel.isHidden = true

        var pc = UIButton.Configuration.gray(); pc.title = "Pausar"; pc.cornerStyle = .capsule
        pauseButton.configuration = pc
        pauseButton.addTarget(self, action: #selector(pauseTapped), for: .touchUpInside)

        var fc = UIButton.Configuration.filled(); fc.title = "Concluir"; fc.cornerStyle = .capsule; fc.buttonSize = .large
        finishButton.configuration = fc
        finishButton.addTarget(self, action: #selector(finishTapped), for: .touchUpInside)

        var cc = UIButton.Configuration.gray(); cc.title = "Cancelar"; cc.cornerStyle = .capsule
        cancelButton.configuration = cc
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        spinner.color = .white
        spinner.hidesWhenStopped = true

        let bottom = UIStackView(arrangedSubviews: [pauseButton, finishButton])
        bottom.spacing = 16

        [statusLabel, trackingLabel, bottom, cancelButton, spinner].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),

            trackingLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            trackingLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            trackingLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),

            cancelButton.topAnchor.constraint(equalTo: trackingLabel.bottomAnchor, constant: 8),
            cancelButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),

            bottom.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            bottom.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        statusLabel.text = "  A iniciar o LiDAR…  "
    }

    private func refreshStats() {
        guard let handler else { return }
        let isPaused = paused
        queue.async {
            let acc = handler.accumulator
            let text = "  \(isPaused ? "PAUSA" : "A captar") • \(formatCount(acc.pointCount)) pontos • \(acc.framesUsed) leituras • \(acc.photos.count) fotos  "
            DispatchQueue.main.async { [weak self] in self?.statusLabel.text = text }
        }
    }

    // MARK: - Ações

    @objc private func pauseTapped() {
        guard let handler else { return }
        paused.toggle()
        let capture = !paused
        queue.async { handler.capturing = capture }
        var c = pauseButton.configuration
        c?.title = paused ? "Continuar" : "Pausar"
        pauseButton.configuration = c
        refreshStats()
    }

    @objc private func cancelTapped() {
        let alert = UIAlertController(title: "Cancelar captura?", message: "Os dados desta captura serão apagados.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Continuar", style: .cancel))
        alert.addAction(UIAlertAction(title: "Descartar", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.uiTimer?.invalidate()
            self.arView.session.pause()
            if let f = self.folder { try? FileManager.default.removeItem(at: f) }
            self.navigationController?.popViewController(animated: true)
        })
        present(alert, animated: true)
    }

    @objc private func finishTapped() {
        guard let handler, let folder else { return }
        finishButton.isEnabled = false
        pauseButton.isEnabled = false
        cancelButton.isEnabled = false
        uiTimer?.invalidate()
        spinner.startAnimating()
        statusLabel.text = "  A gravar nuvem de pontos e malha…  "

        let meshes = (arView.session.currentFrame?.anchors ?? []).compactMap { $0 as? ARMeshAnchor }
        arView.session.pause()

        queue.async {
            handler.capturing = false
            let acc = handler.accumulator
            var files: [URL] = []
            var notes: [String] = []

            let ply = folder.appendingPathComponent("nuvem_lidar.ply")
            do { try acc.writePLY(to: ply); files.append(ply) } catch { notes.append("PLY: \(error.localizedDescription)") }

            if !meshes.isEmpty {
                let obj = folder.appendingPathComponent("malha_lidar.obj")
                do { try MeshOBJWriter.write(meshes, to: obj); files.append(obj) } catch { notes.append("OBJ: \(error.localizedDescription)") }
            }

            let poses = folder.appendingPathComponent("fotos/poses.json")
            do { try acc.writePhotoIndex(to: poses); files.append(poses) } catch { notes.append("Poses: \(error.localizedDescription)") }

            let info = """
            Nuvem de pontos HD - LiDAR iPhone
            Pontos (voxels de \(acc.voxelSize) m, media das leituras): \(acc.pointCount)
            Leituras de profundidade integradas: \(acc.framesUsed)
            Fotografias de referencia: \(acc.photos.count)
            Malha LiDAR: \(meshes.count) blocos
            Coordenadas em metros, eixo Y vertical (gravidade).
            \(notes.joined(separator: "\n"))
            """
            let infoURL = folder.appendingPathComponent("info.txt")
            try? info.write(to: infoURL, atomically: true, encoding: .utf8)
            files.append(infoURL)

            let zip = try? SurveyFolders.zip(folder)
            let result = ExportResult(folder: folder, files: files, zip: zip,
                                      summary: "\(formatCount(acc.pointCount)) pontos • \(acc.photos.count) fotos")

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.spinner.stopAnimating()
                self.statusLabel.text = "  \(result.summary)  "
                self.share(result)
            }
        }
    }

    private func share(_ result: ExportResult) {
        let activity = UIActivityViewController(activityItems: result.shareItems, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = view
        activity.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
        activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
            self?.showMessage("Captura guardada em Ficheiros › No meu iPhone › Levantamento LiDAR › \(result.folder.lastPathComponent).") {
                self?.navigationController?.popViewController(animated: true)
            }
        }
        present(activity, animated: true)
    }

    private func showMessage(_ message: String, then action: (() -> Void)?) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in action?() })
        present(alert, animated: true)
    }
}
