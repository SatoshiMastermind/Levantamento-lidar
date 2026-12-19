import UIKit
import ARKit
import RealityKit

/// Modo "Nuvem de pontos HD": profundidade LiDAR ancorada (deriva corrigida), malha colorida
/// por tipo de superfície durante a captura, avisos de qualidade e fecho de volta no fim.
final class PointCloudViewController: UIViewController {

    private var arView: ARView!
    private var handler: LiDARSessionHandler?
    private var folder: URL?
    private let queue = DispatchQueue(label: "pt.levantamento.nuvem", qos: .userInitiated)
    private let overlay = MeshOverlay()
    private var paused = false
    private var started = false

    private let statusLabel = UILabel()
    private let warningLabel = UILabel()
    private let legend = UILabel()
    private let pauseButton = UIButton(type: .system)
    private let finishButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)
    private let laserButton = UIButton(type: .system)
    private let toast = UILabel()
    private let laser = BoschLaser.shared
    private let crosshair = UIView()
    private let lostBanner = UILabel()
    private var notNormalSince: Date?
    private let haptic = UINotificationFeedbackGenerator()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        if let f = try? SurveyFolders.newFolder(prefix: "NuvemHD") {
            let photos = f.appendingPathComponent("fotos", isDirectory: true)
            if (try? FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)) != nil {
                folder = f
                let h = LiDARSessionHandler(cloud: AnchoredCloud(photoFolder: photos))
                h.photoFolder = photos
                handler = h
            }
        }

        arView = ARView(frame: view.bounds, cameraMode: .ar, automaticallyConfigureSession: false)
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.scene.addAnchor(overlay.root)
        view.addSubview(arView)

        if let handler {
            handler.session = arView.session
            handler.onStatus = { [weak self] warning, stats in
                DispatchQueue.main.async { self?.showStatus(warning: warning, stats: stats) }
            }
            handler.onMeshAnchors = { [weak self] anchors in
                DispatchQueue.main.async { self?.overlay.update(anchors) }
            }
            handler.onMarkSaved = { [weak self] mark in
                DispatchQueue.main.async {
                    self?.showToast("\(mark.id): \(String(format: "%.3f", mark.metros).replacingOccurrences(of: ".", with: ",")) m registada com foto")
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
        if !started { started = true; startSession() }
        laser.onChange = { [weak self] in self?.refreshLaserButton() }
        laser.onMeasurement = { [weak self] m in
            guard let self, let handler = self.handler else { return }
            self.queue.async { handler.addLaser(m) }
        }
        refreshLaserButton()
    }

    private func refreshLaserButton() {
        var c = laserButton.configuration
        switch laser.state {
        case .ready: c?.title = "Bosch ligado — aponte a mira como o laser"; c?.baseBackgroundColor = .systemGreen
        case .scanning, .connecting: c?.title = "A ligar…"; c?.baseBackgroundColor = nil
        default: c?.title = "Ligar Bosch"; c?.baseBackgroundColor = nil
        }
        laserButton.configuration = c
        crosshair.isHidden = laser.state != .ready
    }

    private func showToast(_ text: String) {
        toast.text = "  \(text)  "
        UIView.animate(withDuration: 0.2) { self.toast.alpha = 1 }
        UIView.animate(withDuration: 0.4, delay: 2.0, options: []) { self.toast.alpha = 0 }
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
    }

    // MARK: - Interface

    private func setupOverlay() {
        for l in [statusLabel, warningLabel, legend] {
            l.textColor = .white
            l.textAlignment = .center
            l.numberOfLines = 0
            l.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            l.layer.cornerRadius = 10
            l.clipsToBounds = true
        }
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        warningLabel.font = .preferredFont(forTextStyle: .subheadline)
        warningLabel.textColor = .systemYellow
        warningLabel.isHidden = true
        legend.font = .systemFont(ofSize: 12, weight: .medium)
        legend.attributedText = Self.legendText()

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

        var lc = UIButton.Configuration.gray(); lc.title = "Bosch"; lc.cornerStyle = .capsule
        lc.image = UIImage(systemName: "ruler"); lc.imagePadding = 6
        laserButton.configuration = lc
        laserButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.laser.state == .ready { self.laser.disconnect() } else { self.laser.connect() }
        }, for: .touchUpInside)
        toast.textColor = .black
        toast.backgroundColor = UIColor.systemYellow
        toast.font = .systemFont(ofSize: 15, weight: .semibold)
        toast.textAlignment = .center
        toast.layer.cornerRadius = 10
        toast.clipsToBounds = true
        toast.alpha = 0
        toast.translatesAutoresizingMaskIntoConstraints = false
        laserButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toast)
        view.addSubview(laserButton)

        // Mira central: com o Bosch ligado, aponte o telemóvel na MESMA direção do laser ao disparar
        crosshair.translatesAutoresizingMaskIntoConstraints = false
        crosshair.isUserInteractionEnabled = false
        crosshair.layer.borderColor = UIColor.systemYellow.cgColor
        crosshair.layer.borderWidth = 2
        crosshair.layer.cornerRadius = 22
        crosshair.isHidden = true
        let dot = UIView(frame: CGRect(x: 19, y: 19, width: 6, height: 6))
        dot.backgroundColor = .systemYellow
        dot.layer.cornerRadius = 3
        crosshair.addSubview(dot)
        view.addSubview(crosshair)

        lostBanner.translatesAutoresizingMaskIntoConstraints = false
        lostBanner.backgroundColor = .systemRed
        lostBanner.textColor = .white
        lostBanner.font = .systemFont(ofSize: 17, weight: .bold)
        lostBanner.numberOfLines = 0
        lostBanner.textAlignment = .center
        lostBanner.text = "O iPhone perdeu a localização.\nVolte devagar a uma zona já captada e aponte para ela até esta mensagem desaparecer."
        lostBanner.isHidden = true
        view.addSubview(lostBanner)

        let bottom = UIStackView(arrangedSubviews: [pauseButton, finishButton])
        bottom.spacing = 16
        [statusLabel, warningLabel, legend, bottom, cancelButton, spinner].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            warningLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            warningLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            warningLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            cancelButton.topAnchor.constraint(equalTo: warningLabel.bottomAnchor, constant: 8),
            cancelButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            legend.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -12),
            legend.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            legend.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
            bottom.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            bottom.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            laserButton.topAnchor.constraint(equalTo: warningLabel.bottomAnchor, constant: 8),
            laserButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -60),
            toast.heightAnchor.constraint(equalToConstant: 44),
            toast.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            crosshair.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            crosshair.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            crosshair.widthAnchor.constraint(equalToConstant: 44),
            crosshair.heightAnchor.constraint(equalToConstant: 44),
            lostBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            lostBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            lostBanner.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 90),
            lostBanner.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])
        statusLabel.text = "  A iniciar o LiDAR…  "
    }

    private static func legendText() -> NSAttributedString {
        let s = NSMutableAttributedString(string: "  ")
        s.append(NSAttributedString(string: "▦ ", attributes: [.foregroundColor: UIColor(red: 0.45, green: 0.95, blue: 1.0, alpha: 1)]))
        s.append(NSAttributedString(string: "zona captada — cubra todas as paredes, chão e teto  ", attributes: [.foregroundColor: UIColor.white]))
        return s
    }

    private func updateLost(_ lost: Bool) {
        if lost {
            if notNormalSince == nil { notNormalSince = Date() }
            if let t = notNormalSince, Date().timeIntervalSince(t) > 1.0, lostBanner.isHidden {
                lostBanner.isHidden = false
                haptic.notificationOccurred(.warning)
            }
        } else {
            notNormalSince = nil
            lostBanner.isHidden = true
        }
    }

    private func showStatus(warning: String?, stats: AnchoredCloud.Stats) {
        let lostWords = ["relocalizar", "indisponível", "Localização limitada", "Pouco detalhe"]
        updateLost(warning.map { w in lostWords.contains { w.contains($0) } } ?? false)
        let state = paused ? "PAUSA" : "A captar"
        statusLabel.text = "  \(state) • \(formatCount(stats.points)) pts • \(stats.keyframes) âncoras • \(stats.photos) fotos  "
        warningLabel.isHidden = (warning == nil)
        warningLabel.text = warning.map { "  ⚠︎ \($0)  " }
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
    }

    @objc private func cancelTapped() {
        let alert = UIAlertController(title: "Cancelar captura?", message: "Os dados desta captura serão apagados.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Continuar", style: .cancel))
        alert.addAction(UIAlertAction(title: "Descartar", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.arView.session.pause()
            if let f = self.folder { try? FileManager.default.removeItem(at: f) }
            self.navigationController?.popViewController(animated: true)
        })
        present(alert, animated: true)
    }

    @objc private func finishTapped() {
        let alert = UIAlertController(
            title: "Fechar a volta",
            message: "Para corrigir a deriva, volte ao ponto onde começou e aponte para a mesma zona durante uns segundos. Quando lá estiver, toque em \"Estou no início\".",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Estou no início", style: .default) { [weak self] _ in
            self?.closeLoopCountdown(5)
        })
        alert.addAction(UIAlertAction(title: "Concluir sem fechar", style: .destructive) { [weak self] _ in
            self?.finishCapture(loopClosed: false)
        })
        alert.addAction(UIAlertAction(title: "Continuar a captar", style: .cancel))
        present(alert, animated: true)
    }

    private func closeLoopCountdown(_ n: Int) {
        finishButton.isEnabled = false
        pauseButton.isEnabled = false
        if n <= 0 { finishCapture(loopClosed: true); return }
        statusLabel.text = "  A fechar a volta… mantenha o telemóvel apontado (\(n))  "
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.closeLoopCountdown(n - 1) }
    }

    private func finishCapture(loopClosed: Bool) {
        guard let handler, let folder else { return }
        finishButton.isEnabled = false
        pauseButton.isEnabled = false
        cancelButton.isEnabled = false
        spinner.startAnimating()
        statusLabel.text = "  A corrigir a deriva e a gravar…  "

        let anchors = arView.session.currentFrame?.anchors ?? []
        let meshes = anchors.compactMap { $0 as? ARMeshAnchor }
        arView.session.pause()

        queue.async {
            handler.capturing = false
            let cloud = handler.cloud
            var files: [URL] = []
            var notes: [String] = []
            var report: AnchoredCloud.DriftReport?

            let ply = folder.appendingPathComponent("nuvem_lidar.ply")
            do { report = try cloud.finalize(anchors: anchors, writePLYTo: ply, keyframesTo: folder); files.append(ply) }
            catch { notes.append("PLY: \(error.localizedDescription)") }

            if let report {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent("deriva.json")
                if (try? enc.encode(report).write(to: url)) != nil { files.append(url) }
            }
            if !meshes.isEmpty {
                let obj = folder.appendingPathComponent("malha_lidar.obj")
                do { try MeshOBJWriter.write(meshes, to: obj); files.append(obj) }
                catch { notes.append("OBJ: \(error.localizedDescription)") }
            }
            if !handler.marks.isEmpty {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent("medidas_bosch.json")
                if (try? enc.encode(handler.marks).write(to: url)) != nil { files.append(url) }
            }
            let poses = folder.appendingPathComponent("fotos/poses.json")
            if (try? cloud.writePhotoIndex(to: poses)) != nil { files.append(poses) }

            let info = """
            Levantamento em nuvem - LiDAR iPhone (v1.9, nuvem ancorada, profundidade 0,5-3,5 m, calibracao +1,7 cm por superficie, repassagens nao gravadas)
            Medidas Bosch registadas: \(handler.marks.map { "\($0.id)=\($0.metros)" }.joined(separator: ", "))
            Pontos (voxels de \(cloud.outputVoxel) m): \(cloud.stats.points)
            Leituras de profundidade integradas: \(cloud.stats.frames)
            Leituras ignoradas por repassagem: \(cloud.stats.skippedFrames)
            Ancoras (keyframes): \(cloud.stats.keyframes)
            Volta fechada no ponto inicial: \(loopClosed ? "sim" : "nao")
            Correcao de deriva media / maxima: \(report.map { "\($0.correcaoMediaCm) / \($0.correcaoMaximaCm) cm" } ?? "-")
            Fotografias de referencia: \(cloud.stats.photos)
            Malha LiDAR: \(meshes.count) blocos
            Coordenadas em metros, eixo Y vertical (gravidade).
            \(notes.joined(separator: "\n"))
            """
            let infoURL = folder.appendingPathComponent("info.txt")
            try? info.write(to: infoURL, atomically: true, encoding: .utf8)
            files.append(infoURL)

            let zip = try? SurveyFolders.zip(folder)
            let summary = "\(formatCount(cloud.stats.points)) pontos • deriva corrigida até \(report.map { "\($0.correcaoMaximaCm) cm" } ?? "-")"
            let result = ExportResult(folder: folder, files: files, zip: zip, summary: summary)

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
