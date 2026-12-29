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
    var voltarFim: DispatchWorkItem?
    var nomeProjeto = ""
    var notasGerais = ""
    var checklist: [String: Bool] = [:]

    var arView: ARView!
    var handler: LiDARSessionHandler?
    private var folder: URL?
    let queue = DispatchQueue(label: "pt.levantamento.nuvem", qos: .userInitiated)
    private let overlay = MeshOverlay()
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
    private let mapWarning = PaddedLabel()
    let bottomBar = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let toast = PaddedLabel()
    let laser = BoschLaser.shared
    private let crosshair = UIView()
    private let lostBanner = PaddedLabel()
    private var notNormalSince: Date?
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
        coverTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refreshMap() }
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
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        // Bússola do iPhone: o eixo -Z do mundo aponta para o norte (a planta sai com a seta do norte).
        config.worldAlignment = .gravityAndHeading
        config.planeDetection = [.horizontal, .vertical]
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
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
        let state = paused ? "Pausa · " : ""
        statusLabel.text = "\(state)\(formatCount(stats.points)) pontos"
        warningLabel.isHidden = (warning == nil)
        warningLabel.text = warning.map { "⚠︎ \($0)" }
    }

    /// Mapa de cobertura sempre visível no canto (atualizado de 4 em 4 segundos).
    private func refreshMap() {
        guard let handler, !coverBusy, !paused else { return }
        coverBusy = true
        let cam = arView.session.currentFrame?.camera.transform
        queue.async {
            let res = CoverageMap.compute(points: handler.cloud.snapshotWorld(maxPoints: 120_000), camera: cam)
            DispatchQueue.main.async {
                self.coverBusy = false
                guard let res else { return }
                self.mapButton.setImage(res.image, for: .normal)
                self.mapWarning.isHidden = res.openZones == 0
                if self.zonasAbertas != res.openZones {
                    self.zonasAbertas = res.openZones
                    if self.etapa == .paredes && self.panel == nil { self.mostrarGuia() }
                }
                self.mapWarning.text = "Falta fechar \(res.openZones) zona\(res.openZones == 1 ? "" : "s")"
            }
        }
    }

    private func showCoverage() {
        guard let handler else { return }
        let cam = arView.session.currentFrame?.camera.transform
        showToast("A preparar o mapa…")
        queue.async {
            let res = CoverageMap.compute(points: handler.cloud.snapshotWorld(), camera: cam)
            DispatchQueue.main.async {
                guard let res else { self.showToast("Ainda há poucos pontos."); return }
                let vc = CoverageViewController(result: res)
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
        bottomBar.isUserInteractionEnabled = false
        pauseButton.isEnabled = false
        cancelButton.isEnabled = false
        spinner.startAnimating()
        statusLabel.isHidden = false
        statusLabel.text = "  A corrigir a deriva e a gravar…  "

        let anchors = arView.session.currentFrame?.anchors ?? []
        let meshes = anchors.compactMap { $0 as? ARMeshAnchor }
        arView.session.pause()

        queue.async {
            handler.capturing = false
            handler.applyFinalAnchors(anchors)
            let cloud = handler.cloud
            var files: [URL] = []
            var notes: [String] = []
            var report: AnchoredCloud.DriftReport?

            let ply = folder.appendingPathComponent("nuvem_lidar.ply")
            do { report = try cloud.finalize(anchors: anchors, writePLYTo: ply, keyframesTo: folder); files.append(ply) }
            catch { notes.append("PLY: \(error.localizedDescription)") }

            let las = folder.appendingPathComponent("nuvem_CAD.las")
            if FileManager.default.fileExists(atPath: las.path) { files.append(las) }
            if let cad = cloud.lastCAD, let tpl = Bundle.main.url(forResource: "visualizador", withExtension: "html") {
                let html = folder.appendingPathComponent("nuvem_3D.html")
                var bosch: [String] = []
                for m in handler.marks where m.tipo != "anulada" { bosch.append("\(m.id) " + String(format: "%.3f", m.metros).replacingOccurrences(of: ".", with: ",")) }
                let df = DateFormatter(); df.locale = Locale(identifier: "pt_PT"); df.dateFormat = "dd/MM/yyyy HH:mm"
                let titulo = "Nuvem 3D — \(nome.isEmpty ? folder.lastPathComponent : nome)"
                let sub = "\(formatCount(cad.0.count)) pontos · \(df.string(from: Date())) · metros · mesmas coordenadas do nuvem_CAD.las"
                do {
                    try AnchoredCloud.writeViewer(cad.0, cad.1, template: tpl, titulo: titulo, subtitulo: sub,
                                                  bosch: bosch.isEmpty ? "Sem medidas Bosch." : bosch.joined(separator: " · "),
                                                  malha: AnchoredCloud.meshForViewer(meshes),
                                                  medidas: cloud.boschForViewer(handler.marks.filter { $0.tipo != "anulada" }, anchors: anchors), to: html)
                    files.append(html)
                } catch { notes.append("Visualizador: \(error.localizedDescription)") }
                cloud.lastCAD = nil
            }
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
            if !handler.vaos.isEmpty {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent("vaos.json")
                if (try? enc.encode(handler.vaos).write(to: url)) != nil { files.append(url) }
            }
            if !handler.marks.isEmpty {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent("medidas_bosch.json")
                if (try? enc.encode(handler.marks).write(to: url)) != nil { files.append(url) }
            }
            func gravar<T: Encodable>(_ valor: T, _ nomeFicheiro: String) {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent(nomeFicheiro)
                if (try? enc.encode(valor).write(to: url)) != nil { files.append(url) }
            }
            if !handler.divisoes.isEmpty { gravar(handler.divisoes, "divisoes.json") }
            if !handler.notas.isEmpty { gravar(handler.notas, "notas.json") }
            gravar(checklist, "lista_final.json")
            gravar(FinishViewController.faltas(vaos: handler.vaos, marks: handler.marks, divisoes: handler.divisoes), "faltas.json")
            if !notasGerais.isEmpty {
                let url = folder.appendingPathComponent("notas_gerais.txt")
                if (try? notasGerais.write(to: url, atomically: true, encoding: .utf8)) != nil { files.append(url) }
            }
            if !nome.isEmpty {
                let url = folder.appendingPathComponent("projeto.txt")
                if (try? nome.write(to: url, atomically: true, encoding: .utf8)) != nil { files.append(url) }
            }
            let poses = folder.appendingPathComponent("fotos/poses.json")
            if (try? cloud.writePhotoIndex(to: poses)) != nil { files.append(poses) }

            var medidas: [String] = []
            for m in handler.marks {
                let extra: String = m.vao ?? ""
                medidas.append("\(m.id)=\(m.metros) [\(m.tipo) \(extra)]")
            }
            let medidasTxt: String = medidas.joined(separator: ", ")
            var vs: [String] = []
            for v in handler.vaos {
                let dob: String = v.dobradica ?? "-"
                let ab: String = v.abre ?? "-"
                vs.append("\(v.id) \(v.categoria) \(v.tipo) dob=\(dob) abre=\(ab)")
            }
            let vaosTxt: String = vs.joined(separator: "; ")
            let info = """
            Levantamento em nuvem - LiDAR iPhone (v5.1, nome da divisao primeiro, cada medida identificada, aviso de ponto fora da parede, altura, peitoril, distancias e espessura, lado do puxador, faltas e incoerencias no fim, percurso guiado, desfazer, completar no fim, valor do medidor em grande com anular, um ponto por vao, altura digitada, notas gerais, divisoes, pe-direito, notas, elementos, posicao dos vaos a parede de referencia, nome do projeto, pontos ancorados, malha no visualizador, medidas Bosch nas paredes, mapa de cobertura, vaos marcados, nuvem ancorada, profundidade 0,5-3,5 m, calibracao +1,7 cm por superficie, repassagens nao gravadas)
            Tipo de espaco: \(tipoEspaco)
            Medidas Bosch registadas: \(medidasTxt)
            Vaos marcados: \(vaosTxt)
            Pontos (voxels de \(cloud.outputVoxel) m): \(cloud.stats.points)
            Leituras de profundidade integradas: \(cloud.stats.frames)
            Leituras ignoradas por repassagem: \(cloud.stats.skippedFrames)
            Ancoras (keyframes): \(cloud.stats.keyframes)
            Volta fechada no ponto inicial: \(loopClosed ? "sim" : "nao")
            Deslocacao das ancoras media / maxima: \(report.map { "\($0.correcaoMediaCm) / \($0.correcaoMaximaCm) cm" } ?? "-") (inclui a reorientacao pela bussola, que roda o referencial todo: valores grandes aqui nao sao erro da nuvem)
            Fotografias de referencia: \(cloud.stats.photos)
            Malha LiDAR: \(meshes.count) blocos
            Coordenadas em metros, eixo Y vertical (gravidade).
            norte.json: direcao do norte na planta (bussola do iPhone, precisao tipica +-10 graus, a confirmar).
            nuvem_3D.html: visualizador 3D com medicao (abre no browser, sem internet).
            nuvem_CAD.las: para ZWCAD/AutoCAD (Inserir > Nuvem de pontos). Metros, Z para cima, chao em Z=0, paredes alinhadas com X/Y.
            \(notes.joined(separator: "\n"))
            """
            let infoURL = folder.appendingPathComponent("info.txt")
            try? info.write(to: infoURL, atomically: true, encoding: .utf8)
            files.append(infoURL)

            let zip = try? SurveyFolders.zip(folder)
            let summary = "\(formatCount(cloud.stats.points)) pontos • âncoras ajustadas"
            let result = ExportResult(folder: folder, files: files, zip: zip, summary: summary)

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
        for l in [statusLabel, warningLabel, mapWarning, toast, lostBanner] {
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
        mapWarning.backgroundColor = .systemRed
        mapWarning.isHidden = true
        toast.backgroundColor = Tema.laranja
        toast.textColor = .black
        toast.font = .systemFont(ofSize: 15, weight: .semibold)
        toast.alpha = 0
        lostBanner.backgroundColor = UIColor.systemRed.withAlphaComponent(0.92)
        lostBanner.font = .boldSystemFont(ofSize: 17)
        lostBanner.text = "PAREDE O PERCURSO\nSeguimento perdido: volte devagar a uma zona já captada."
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

        [left, mapButton, mapWarning, small, warningLabel, crosshair, lostBanner, bottomBar, spinner, toast].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            left.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            left.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 14),
            mapButton.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            mapButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -14),
            mapButton.widthAnchor.constraint(equalToConstant: 124),
            mapButton.heightAnchor.constraint(equalToConstant: 124),
            mapWarning.topAnchor.constraint(equalTo: mapButton.bottomAnchor, constant: 6),
            mapWarning.trailingAnchor.constraint(equalTo: mapButton.trailingAnchor),
            small.topAnchor.constraint(equalTo: mapButton.bottomAnchor, constant: 40),
            small.trailingAnchor.constraint(equalTo: mapButton.trailingAnchor),
            warningLabel.topAnchor.constraint(equalTo: left.bottomAnchor, constant: 8),
            warningLabel.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            warningLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.62),
            crosshair.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            crosshair.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            crosshair.widthAnchor.constraint(equalToConstant: 44),
            crosshair.heightAnchor.constraint(equalToConstant: 44),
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
