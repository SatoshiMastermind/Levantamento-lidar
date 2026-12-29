import UIKit
import ARKit
import RealityKit

/// Captura da nuvem de pontos (profundidade LiDAR ancorada) com ecrã simplificado:
/// um passo de cada vez (ver Guia.swift), painéis que não tapam a mira e Bosch associado no momento.
final class PointCloudViewController: UIViewController {

    var tipoEspaco: String
    var etapa: Etapa = .paredes
    var feitos: [Feito] = []
    var bolasAtuais: [AnchorEntity] = []
    var zonasAbertas = 0
    private var zonas: [ZonasPorFechar.Zona] = []
    private var marcasZonas: [AnchorEntity] = []
    private let zonasButton = UIButton(type: .system)
    private var ultimasZonas = Date.distantPast
    var voltarFim: DispatchWorkItem?
    var nomeProjeto = ""
    var notasGerais = ""
    var checklist: [String: Bool] = [:]

    var arView: ARView!
    var handler: LiDARSessionHandler?
    private var folder: URL?
    let queue = DispatchQueue(label: "pt.levantamento.nuvem", qos: .userInitiated)
    var paused = false
    private var started = false

    let divisaoButton = UIButton(type: .system)
    private let statusLabel = PaddedLabel()
    private let warningLabel = PaddedLabel()
    let laserButton = UIButton(type: .system)
    let peButton = UIButton(type: .system)
    let pauseButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let mapButton = UIButton(type: .custom)
    let bottomBar = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let toast = PaddedLabel()
    let laser = BoschLaser.shared
    private let crosshair = UIView()
    private let lostBanner = PaddedLabel()
    private let continuarButton = UIButton(type: .system)
    private var perdidoDesde: Date?
    private var parouPorCalor = false
    let haptic = UINotificationFeedbackGenerator()
    private var coverTimer: Timer?
    private var coverBusy = false

    // Estado da captura
    var panel: UIView?
    var draft: VaoDraft?
    var elemento: ElementoDraft?
    var vaoCount = 0
    var notaCount = 0
    var boschCount = 0
    var armado: (tipo: String, vao: String?)?
    var boschCard: UIView?
    var boschCardWork: DispatchWorkItem?
    var boschLigado = false
    var vaosFeitos: [VaoResumo] = []
    var peMedidas: [(divisao: String, metros: Double)] = []
    var medidasLivres: Set<String> = []
    var divisaoNome = ""
    var pedirDivisao = false
    var valoresMedidas: [String: Double] = [:]
    var aVerificar = false
    var voltarFimDepoisDeIdentificar = false

    init(tipoEspaco: String) {
        self.tipoEspaco = tipoEspaco
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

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
        // desenhar o mínimo: menos calor
        arView.renderOptions = [.disablePersonOcclusion, .disableDepthOfField, .disableMotionBlur, .disableHDR,
                                .disableFaceMesh, .disableAREnvironmentLighting, .disableCameraGrain, .disableGroundingShadows]
        arView.contentScaleFactor = 1.5
        view.addSubview(arView)

        if let handler {
            handler.session = arView.session
            handler.cloud.ficheiroAncoras = folder?.appendingPathComponent("ancoras.bin")
            handler.onStatus = { [weak self] warning, stats, perdido, muitoQuente in
                DispatchQueue.main.async { self?.showStatus(warning: warning, stats: stats, perdido: perdido, muitoQuente: muitoQuente) }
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
        laser.onChange = { [weak self] in
            guard let self else { return }
            self.refreshLaserButton()
            let ligado = self.laser.state == .ready
            if ligado != self.boschLigado { self.boschLigado = ligado; if self.presentedViewController == nil { if self.draft != nil { self.showPasso() } else if self.panel == nil { self.mostrarGuia() } } }
        }
        laser.onMeasurement = { [weak self] m in self?.boschMeasured(m) }
        boschLigado = laser.state == .ready
        refreshLaserButton()
        coverTimer?.invalidate()
        coverTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshMap() }
    }

    func refreshLaserButton() {
        var c = Tema.chip(laser.state == .ready ? "Bosch ligado" : "Ligar Bosch")
        if laser.state == .scanning || laser.state == .connecting { c.title = "A ligar…" }
        c.image = UIImage(systemName: "ruler"); c.imagePadding = 6
        if laser.state == .ready { c.baseForegroundColor = Tema.verde }
        laserButton.configuration = c
        crosshair.layer.borderColor = (laser.state == .ready ? Tema.laranja : UIColor.white).cgColor
    }

    // MARK: - Mira, avisos e mapa

    func currentDepthPoint() -> [Float]? {
        guard let f = arView.session.currentFrame, let p = Self.depthPoint(f) else { return nil }
        return [p.x, p.y, p.z]
    }

    func addMarker(_ p: [Float]?, color: UIColor = .systemOrange) {
        guard let p else { return }
        let anchor = AnchorEntity(world: SIMD3<Float>(p[0], p[1], p[2]))
        let ball = ModelEntity(mesh: .generateSphere(radius: 0.03), materials: [UnlitMaterial(color: color)])
        anchor.addChild(ball)
        arView.scene.addAnchor(anchor)
        bolasAtuais.append(anchor)
    }

    func showToast(_ text: String) {
        toast.text = text
        view.bringSubviewToFront(toast)
        toast.layer.removeAllAnimations()
        toast.alpha = 1
        UIView.animate(withDuration: 0.4, delay: 2.0, options: []) { self.toast.alpha = 0 }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        coverTimer?.invalidate()
    }

    /// Ponto da superfície no centro do ecrã a partir da profundidade LiDAR (mediana 7x7, confiança alta).
    static func depthPoint(_ frame: ARFrame) -> SIMD4<Float>? {
        guard let sd = frame.sceneDepth else { return nil }
        let dm = sd.depthMap
        CVPixelBufferLockBaseAddress(dm, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dm, .readOnly) }
        let w = CVPixelBufferGetWidth(dm), h = CVPixelBufferGetHeight(dm)
        guard let base = CVPixelBufferGetBaseAddress(dm) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(dm)
        var conf: UnsafeMutableRawPointer? = nil
        var confRow = 0
        if let cm = sd.confidenceMap {
            CVPixelBufferLockBaseAddress(cm, .readOnly)
            conf = CVPixelBufferGetBaseAddress(cm); confRow = CVPixelBufferGetBytesPerRow(cm)
        }
        defer { if let cm = sd.confidenceMap { CVPixelBufferUnlockBaseAddress(cm, .readOnly) } }
        var vals: [Float] = []
        let cx = w / 2, cy = h / 2
        for dy in -3...3 {
            for dx in -3...3 {
                let x = cx + dx, y = cy + dy
                let d = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)[x]
                var ok = d > 0.2 && d < 6
                if let conf { ok = ok && conf.advanced(by: y * confRow).assumingMemoryBound(to: UInt8.self)[x] >= 1 }
                if ok { vals.append(d) }
            }
        }
        guard vals.count >= 8 else { return nil }
        vals.sort()
        let d = vals[vals.count / 2] + 0.017
        // centro do ecrã = centro da imagem; raio da câmara pelo ponto principal
        let K = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let u = Float(res.width) / 2, v = Float(res.height) / 2
        let xn = (u - K[2][0]) / K[0][0], yn = (v - K[2][1]) / K[1][1]
        let pc = SIMD4<Float>(xn * d, -yn * d, -d, 1)
        return frame.camera.transform * pc
    }

    /// Âncora ARKit num ponto: no fim dá a posição já corrigida (deriva e bússola).
    func ancorar(_ p: [Float]?) -> String? {
        guard let p else { return nil }
        var t = matrix_identity_float4x4; t.columns.3 = SIMD4<Float>(p[0], p[1], p[2], 1)
        let a = ARAnchor(name: "ponto", transform: t)
        arView.session.add(anchor: a)
        return a.identifier.uuidString
    }

    func ancorarPose(_ t: simd_float4x4) -> String {
        let a = ARAnchor(name: "pose", transform: t)
        arView.session.add(anchor: a)
        return a.identifier.uuidString
    }

    /// Distância da ombreira mais próxima à parede de referência, medida ao longo do vão (paralela à parede do vão).
    static func distAoLongo(_ a: [Float]?, _ b: [Float]?, _ w: [Float]) -> Double? {
        guard let a, let b else { return nil }
        var ux = b[0] - a[0], uz = b[2] - a[2]
        let n = (ux * ux + uz * uz).squareRoot(); guard n > 0.2 else { return nil }
        ux /= n; uz /= n
        let da = abs((w[0] - a[0]) * ux + (w[2] - a[2]) * uz), db = abs((w[0] - b[0]) * ux + (w[2] - b[2]) * uz)
        return Double(min(da, db))
    }

    private func startSession() {
        // Leve de propósito: sem malha 3D nem deteção de planos (era o que mais aquecia o iPhone).
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        // Só a gravidade: a bússola rodava o mundo perto de metal. O norte é medido à parte.
        config.worldAlignment = .gravity
        let formatos = ARWorldTrackingConfiguration.supportedVideoFormats.filter {
            abs($0.imageResolution.width / $0.imageResolution.height - 4.0 / 3.0) < 0.01 && $0.imageResolution.width >= 1280
        }
        if let f = formatos.min(by: { ($0.framesPerSecond, $0.imageResolution.width) < ($1.framesPerSecond, $1.imageResolution.width) }) {
            config.videoFormat = f
        }
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    private func updateLost(_ perdido: Bool) {
        if perdido {
            if perdidoDesde == nil {
                perdidoDesde = Date()
                haptic.notificationOccurred(.error)
            }
            lostBanner.isHidden = false
            continuarButton.isHidden = Date().timeIntervalSince(perdidoDesde ?? Date()) < 8
        } else {
            if perdidoDesde != nil { showToast("Posição recuperada. Pode continuar.") }
            perdidoDesde = nil
            lostBanner.isHidden = true
            continuarButton.isHidden = true
        }
    }

    private func continuarDaqui() {
        guard let handler else { return }
        let a = UIAlertController(title: "Continuar daqui?",
                                  message: "Use só se não conseguir voltar. A parte seguinte fica marcada à parte, para ser alinhada depois.",
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Vou voltar atrás", style: .cancel))
        a.addAction(UIAlertAction(title: "Continuar daqui", style: .destructive) { [weak self] _ in
            self?.queue.async { handler.vigia.aceitar(); handler.cloud.novoTroco() }
        })
        present(a, animated: true)
    }

    private func showStatus(warning: String?, stats: AnchoredCloud.Stats, perdido: Bool, muitoQuente: Bool) {
        updateLost(perdido)
        let state = paused ? "Pausa · " : ""
        statusLabel.text = "\(state)\(formatCount(stats.points)) pontos"
        warningLabel.isHidden = (warning == nil)
        warningLabel.text = warning.map { "⚠︎ \($0)" }
        if muitoQuente && !paused && !parouPorCalor {
            parouPorCalor = true
            pauseTapped()
            showMessage("O iPhone está demasiado quente. A captação ficou em pausa; o que mediu está gravado. Deixe arrefecer ou termine.", then: nil)
        }
    }

    /// Mapa leve no canto e procura de zonas por fechar (fora da fila de captura).
    private func refreshMap() {
        guard let handler, !coverBusy, !paused else { return }
        coverBusy = true
        let cam = arView.session.currentFrame?.camera.transform
        let quente = ProcessInfo.processInfo.thermalState == .serious
        let procurar = Date().timeIntervalSince(ultimasZonas) > (quente ? 10 : 4)
        if procurar { ultimasZonas = Date() }
        let anteriores = zonas
        queue.async {
            // só se copiam os dados na fila de captura; as contas são feitas à parte
            let celulas = handler.cloud.celulasMapa, percurso = handler.cloud.percurso
            let pontos = procurar ? handler.cloud.pontosLeves() : []
            DispatchQueue.global(qos: .utility).async {
                let novas = procurar ? ZonasPorFechar.detetar(pontos) : anteriores
                let img = MapaLeve.desenhar(celulas: celulas, percurso: percurso, camara: cam, zonas: novas.map { $0.centro }, lado: 480)
                DispatchQueue.main.async {
                    self.coverBusy = false
                    if let img { self.mapButton.setImage(img, for: .normal) }
                    self.mostrarZonas(novas, redesenhar: procurar)
                }
            }
        }
    }

    /// Marcas vermelhas no próprio ecrã da câmara e a indicação de para onde ir.
    private func mostrarZonas(_ novas: [ZonasPorFechar.Zona], redesenhar: Bool) {
        zonas = novas
        if redesenhar {
            marcasZonas.forEach { arView.scene.removeAnchor($0) }
            marcasZonas = novas.prefix(5).map { z in
                let a = AnchorEntity(world: z.centro)
                let poste = ModelEntity(mesh: .generateBox(width: 0.06, height: 1.6, depth: 0.06),
                                        materials: [UnlitMaterial(color: .systemRed)])
                let bola = ModelEntity(mesh: .generateSphere(radius: 0.12), materials: [UnlitMaterial(color: .systemRed)])
                bola.position = SIMD3<Float>(0, 0.9, 0)
                a.addChild(poste); a.addChild(bola)
                arView.scene.addAnchor(a)
                return a
            }
        }
        if let cam = arView.session.currentFrame?.camera.transform,
           let perto = novas.min(by: { simd_distance($0.centro, AnchoredCloud.position(cam)) < simd_distance($1.centro, AnchoredCloud.position(cam)) }) {
            var c = Tema.botao("Falta captar \(ZonasPorFechar.indicacao(perto, camara: cam))", cheio: true)
            c.baseBackgroundColor = .systemRed
            c.baseForegroundColor = .white
            zonasButton.configuration = c
            zonasButton.isHidden = false
        } else {
            zonasButton.isHidden = true
        }
        if zonasAbertas != novas.count {
            zonasAbertas = novas.count
            if etapa == .paredes && panel == nil { mostrarGuia() }
        }
    }

    private func showCoverage() {
        guard let handler else { return }
        let cam = arView.session.currentFrame?.camera.transform
        let centros = zonas.map { $0.centro }
        queue.async {
            let img = MapaLeve.desenhar(celulas: handler.cloud.celulasMapa, percurso: handler.cloud.percurso, camara: cam, zonas: centros, lado: 1200)
            DispatchQueue.main.async {
                guard let img else { self.showToast("Ainda há poucos pontos."); return }
                let vc = MapaViewController(imagem: img)
                vc.modalPresentationStyle = .pageSheet
                self.present(vc, animated: true)
            }
        }
    }

    // MARK: - Ações

    func pauseTapped() {
        guard let handler else { return }
        paused.toggle()
        let capture = !paused
        queue.async { handler.capturing = capture }
        pauseButton.configuration = Tema.chip(paused ? "Continuar" : "Pausar")
    }

    private func cancelTapped() {
        let alert = UIAlertController(title: "Cancelar captura?", message: "Os dados desta captura serão apagados.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Continuar", style: .cancel))
        alert.addAction(UIAlertAction(title: "Descartar", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.coverTimer?.invalidate()
            self.arView.session.pause()
            if let f = self.folder { try? FileManager.default.removeItem(at: f) }
            self.navigationController?.popViewController(animated: true)
        })
        present(alert, animated: true)
    }

    /// Ecrã de fim: nome, o que falta e lista de verificação.
    func finishTapped() {
        guard let handler else { return }
        voltarFim?.cancel()
        closePanel()
        armado = nil
        queue.async {
            let faltas = FinishViewController.faltas(vaos: handler.vaos, marks: handler.marks, divisoes: handler.divisoes)
            let resumo = "\(formatCount(handler.cloud.stats.points)) pontos · \(handler.vaos.count) vãos e elementos · \(handler.marks.count) medidas · \(handler.notas.count) notas"
            DispatchQueue.main.async {
                let vc = FinishViewController(nome: self.nomeProjeto, resumo: resumo, faltas: faltas,
                                              tipo: self.tipoEspaco, marcadas: self.checklist)
                vc.onTipo = { [weak self] t in self?.tipoEspaco = t }
                vc.onCompletar = { [weak self] f in self?.completar(f) }
                vc.notasGerais = self.notasGerais
                vc.onClose = { [weak self] nome, notas, marcadas, concluir in
                    self?.nomeProjeto = nome
                    self?.notasGerais = notas
                    self?.checklist = marcadas
                    if concluir { self?.askCloseLoop() } else { self?.mostrarGuia() }
                }
                vc.modalPresentationStyle = .fullScreen
                self.present(vc, animated: true)
            }
        }
    }

    private func askCloseLoop() {
        let alert = UIAlertController(
            title: "Fechar a volta",
            message: "Volte ao ponto onde começou, aponte para a mesma zona e toque em \"Estou no início\".",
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
        bottomBar.isUserInteractionEnabled = false
        pauseButton.isEnabled = false
        if n <= 0 { finishCapture(loopClosed: true); return }
        statusLabel.isHidden = false
        statusLabel.text = "  A fechar a volta… mantenha o telemóvel apontado (\(n))  "
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.closeLoopCountdown(n - 1) }
    }

    func finishCapture(loopClosed: Bool) {
        guard let handler, let folder else { return }
        let nome = nomeProjeto, tipoEspaco = self.tipoEspaco, checklist = self.checklist, notasGerais = self.notasGerais
        coverTimer?.invalidate(); closePanel()
        zonasButton.isHidden = true
        bottomBar.isUserInteractionEnabled = false
        pauseButton.isEnabled = false
        cancelButton.isEnabled = false
        spinner.startAnimating()
        statusLabel.isHidden = false
        statusLabel.text = "  A corrigir a deriva e a gravar…  "

        let finais = arView.session.currentFrame?.anchors ?? []
        arView.session.pause()

        queue.async {
            handler.capturing = false
            var transforms = handler.transformacoes
            for a in finais { transforms[a.identifier] = a.transform }
            let result = GravarLevantamento.gravar(handler: handler, folder: folder, transforms: transforms, nome: nome,
                                                   tipoEspaco: tipoEspaco, checklist: checklist, notasGerais: notasGerais,
                                                   loopClosed: loopClosed, recuperado: false)

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.spinner.stopAnimating()
                self.statusLabel.text = "  \(result.summary)  "
                self.share(result)
            }
        }
    }

    // MARK: - Interface

    private func setupOverlay() {
        for l in [statusLabel, warningLabel, toast, lostBanner] {
            l.textColor = .white
            l.textAlignment = .center
            l.numberOfLines = 0
            l.backgroundColor = Tema.fundo.withAlphaComponent(0.82)
            l.layer.cornerRadius = 12
            l.clipsToBounds = true
            l.font = .systemFont(ofSize: 13, weight: .semibold)
        }
        warningLabel.textColor = .systemYellow
        warningLabel.isHidden = true
        toast.backgroundColor = Tema.laranja
        toast.textColor = .black
        toast.font = .systemFont(ofSize: 15, weight: .semibold)
        toast.alpha = 0
        lostBanner.backgroundColor = UIColor.systemRed.withAlphaComponent(0.92)
        lostBanner.font = .boldSystemFont(ofSize: 17)
        lostBanner.text = "PERDEU A POSIÇÃO\nVolte devagar ao último sítio onde estava bem.\nNada está a ser gravado."
        lostBanner.isHidden = true

        var dc = Tema.botao("Divisão  ›", cheio: true); dc.buttonSize = .medium
        divisaoButton.configuration = dc
        divisaoButton.addAction(UIAction { [weak self] _ in self?.divisaoTapped() }, for: .touchUpInside)
        peButton.configuration = Tema.chip("Pé-direito  ›")
        peButton.addAction(UIAction { [weak self] _ in self?.peDireitoTapped() }, for: .touchUpInside)
        laserButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.laser.state == .ready { self.laser.disconnect() } else { self.laser.connect() }
        }, for: .touchUpInside)
        pauseButton.configuration = Tema.chip("Pausar")
        pauseButton.addAction(UIAction { [weak self] _ in self?.pauseTapped() }, for: .touchUpInside)
        cancelButton.configuration = Tema.chip("Cancelar")
        cancelButton.addAction(UIAction { [weak self] _ in self?.cancelTapped() }, for: .touchUpInside)

        mapButton.backgroundColor = Tema.fundo.withAlphaComponent(0.86)
        mapButton.layer.cornerRadius = 16
        mapButton.clipsToBounds = true
        mapButton.imageView?.contentMode = .scaleAspectFit
        mapButton.addAction(UIAction { [weak self] _ in self?.showCoverage() }, for: .touchUpInside)
        zonasButton.isHidden = true
        zonasButton.addAction(UIAction { [weak self] _ in self?.showCoverage() }, for: .touchUpInside)
        continuarButton.configuration = Tema.botao("Não consigo voltar: continuar daqui", cheio: false)
        continuarButton.backgroundColor = Tema.fundo.withAlphaComponent(0.9)
        continuarButton.isHidden = true
        continuarButton.addAction(UIAction { [weak self] _ in self?.continuarDaqui() }, for: .touchUpInside)

        bottomBar.axis = .vertical

        crosshair.isUserInteractionEnabled = false
        crosshair.layer.borderColor = UIColor.white.cgColor
        crosshair.layer.borderWidth = 2
        crosshair.layer.cornerRadius = 22
        let dot = UIView(frame: CGRect(x: 19, y: 19, width: 6, height: 6))
        dot.backgroundColor = Tema.laranja
        dot.layer.cornerRadius = 3
        crosshair.addSubview(dot)
        spinner.color = .white
        spinner.hidesWhenStopped = true

        let left = UIStackView(arrangedSubviews: [divisaoButton, laserButton, statusLabel])
        statusLabel.isHidden = true
        left.axis = .vertical
        left.alignment = .leading
        left.spacing = 8
        let small = UIStackView(arrangedSubviews: [cancelButton])
        small.axis = .vertical
        small.alignment = .trailing
        small.spacing = 8

        [left, mapButton, small, warningLabel, crosshair, zonasButton, lostBanner, continuarButton, bottomBar, spinner, toast].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            left.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            left.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 14),
            mapButton.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            mapButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -14),
            mapButton.widthAnchor.constraint(equalToConstant: 156),
            mapButton.heightAnchor.constraint(equalToConstant: 156),
            small.topAnchor.constraint(equalTo: mapButton.bottomAnchor, constant: 40),
            small.trailingAnchor.constraint(equalTo: mapButton.trailingAnchor),
            warningLabel.topAnchor.constraint(equalTo: left.bottomAnchor, constant: 8),
            warningLabel.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            warningLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.62),
            crosshair.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            crosshair.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            crosshair.widthAnchor.constraint(equalToConstant: 44),
            crosshair.heightAnchor.constraint(equalToConstant: 44),
            zonasButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            zonasButton.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -8),
            zonasButton.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
            continuarButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            continuarButton.topAnchor.constraint(equalTo: crosshair.bottomAnchor, constant: 16),
            lostBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            lostBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            lostBanner.bottomAnchor.constraint(equalTo: crosshair.topAnchor, constant: -24),
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.56),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: crosshair.topAnchor, constant: -20),
            toast.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32)
        ])
        mostrarGuia()
    }

    private func share(_ result: ExportResult) {
        let activity = UIActivityViewController(activityItems: result.shareItems, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = view
        activity.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
        activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
            guard let self else { return }
            let html = result.folder.appendingPathComponent("nuvem_3D.html")
            let a = UIAlertController(title: "Levantamento guardado",
                                      message: "Ficheiros › No meu iPhone › Levantamento LiDAR › \(result.folder.lastPathComponent)",
                                      preferredStyle: .alert)
            if FileManager.default.fileExists(atPath: html.path) {
                a.addAction(UIAlertAction(title: "Ver nuvem 3D", style: .default) { _ in
                    guard let nav = self.navigationController else { return }
                    var vcs = nav.viewControllers; vcs.removeLast(); vcs.append(ViewerViewController(file: html))
                    nav.setViewControllers(vcs, animated: true)
                })
            }
            a.addAction(UIAlertAction(title: "Fechar", style: .cancel) { _ in self.navigationController?.popViewController(animated: true) })
            self.present(a, animated: true)
        }
        present(activity, animated: true)
    }

    private func showMessage(_ message: String, then action: (() -> Void)?) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in action?() })
        present(alert, animated: true)
    }
}
