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
    private let vaoButton = UIButton(type: .system)
    private let modeButton = UIButton(type: .system)
    private var modoPontas = false
    private var proximaPonta = "A"
    private var vaoCount = 0
    private var vaoArmado: String?
    private var boschCount = 0
    private var vaoDistArmado: String?
    private var vaosLidar: [(id: String, desc: String, w: Double)] = []
    private var vaosLigados: Set<String> = []
    private let widthButton = UIButton(type: .system)
    private let coverButton = UIButton(type: .system)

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
                    let v = String(format: "%.3f", mark.metros).replacingOccurrences(of: ".", with: ",")
                    let oque: String
                    switch mark.tipo {
                    case "largura_vao": oque = "largura de \(mark.vao ?? "vão")"
                    case "ponta_parede_A": oque = "parede, ponta A"
                    case "ponta_parede_B": oque = "parede, ponta B"
                    default: oque = "medida livre"
                    }
                    self?.showToast("\(mark.id) \(oque): \(v) m")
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
            var tipo = "livre"
            var vao: String? = nil
            if let a = self.vaoDistArmado {
                tipo = "distancia_parede"; vao = a; self.vaoDistArmado = nil
                self.showToast("\(a): distância à parede registada")
            } else if let a = self.vaoArmado {
                tipo = "largura_vao"; vao = a; self.vaosLigados.insert(a); self.vaoArmado = nil; self.widthButton.isHidden = true
            } else if self.modoPontas {
                tipo = "ponta_parede_" + self.proximaPonta
                self.proximaPonta = self.proximaPonta == "A" ? "B" : "A"
                self.refreshModeButton()
            }
            self.boschCount += 1
            let mid = "M\(self.boschCount)"
            self.queue.async { handler.addLaser(m, tipo: tipo, vao: vao) }
            if tipo == "livre" { self.perguntarMedida(mid, m) }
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
        crosshair.layer.borderColor = (laser.state == .ready ? UIColor.systemYellow : UIColor.white.withAlphaComponent(0.8)).cgColor
    }

    private func refreshModeButton() {
        var c = modeButton.configuration
        c?.title = modoPontas ? "Bosch: pontas de parede (\(proximaPonta))" : "Bosch: medida livre"
        c?.baseBackgroundColor = modoPontas ? .systemTeal : nil
        modeButton.configuration = c
    }

    // MARK: - Marcação de vãos

    private func pick(_ title: String, _ message: String?, _ options: [String], _ done: @escaping (String) -> Void) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        for o in options { a.addAction(UIAlertAction(title: o, style: .default) { _ in done(o) }) }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.popoverPresentationController?.sourceView = view
        a.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 120, width: 1, height: 1)
        present(a, animated: true)
    }

    @objc private func vaoTapped() {
        guard let frame = arView.session.currentFrame else { return }
        let center = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        var p: SIMD4<Float>? = Self.depthPoint(frame)
        if p == nil { p = arView.raycast(from: center, allowing: .estimatedPlane, alignment: .any).first?.worldTransform.columns.3 }
        let t = frame.camera.transform
        let pose = [t.columns.0, t.columns.1, t.columns.2, t.columns.3].map { [$0.x, $0.y, $0.z, $0.w] }
        let image = frame.capturedImage
        let ts = frame.timestamp
        let ponto: [Float]? = p.map { [$0.x, $0.y, $0.z] }

        var jambs: ([Float]?, [Float]?) = (nil, nil)
        var alturas: ([Float]?, [Float]?) = (nil, nil)
        var parede: [Float]? = nil
        let proximoId = "V\(vaoCount + 1)"
        let save: (String, String, String?, String?) -> Void = { [weak self] cat, tipo, dob, abre in
            guard let self, let handler = self.handler else { return }
            self.vaoCount += 1
            let id = "V\(self.vaoCount)"
            var v = VaoMark(id: id, categoria: cat, tipo: tipo, dobradica: dob, abre: abre, ponto: ponto,
                            poseColunas: pose, foto: "vao_\(id).jpg", anchorId: nil, timestamp: ts, larguraBosch: nil)
            v.dobradicaPonto = jambs.0
            v.ombreiraPonto = jambs.1
            v.peitorilPonto = alturas.0
            v.vergaPonto = alturas.1
            v.paredeRefPonto = parede
            if let w = parede { v.distanciaParedeLiDAR = Self.distAoLongo(jambs.0, jambs.1, w) }
            var an: [String: String] = ["pose": self.ancorarPose(t)]
            if let id = self.ancorar(ponto) { an["ponto"] = id }
            if let id = self.ancorar(jambs.0) { an["dobradica"] = id }
            if let id = self.ancorar(jambs.1) { an["ombreira"] = id }
            if let id = self.ancorar(alturas.0) { an["peitoril"] = id }
            if let id = self.ancorar(alturas.1) { an["verga"] = id }
            if let id = self.ancorar(parede) { an["parede"] = id }
            v.ancoras = an
            if let a = jambs.0, let b = jambs.1 {
                let dx = a[0] - b[0], dz = a[2] - b[2]
                v.larguraLiDAR = Double((dx * dx + dz * dz).squareRoot())
                self.vaosLidar.append((id, "\(cat) \(tipo.lowercased())", v.larguraLiDAR ?? 0))
            }
            self.queue.async { handler.addVao(v, image: image) }
            if let p { self.addMarker(SIMD3<Float>(p.x, p.y, p.z)) }
            self.haptic.notificationOccurred(.success)
            self.showToast("\(id): \(cat) \(tipo.lowercased()) registado")
            var wc = self.widthButton.configuration
            wc?.title = "Medir largura de \(id) com o Bosch"
            self.widthButton.configuration = wc
            self.widthButton.tag = self.vaoCount
            self.widthButton.isHidden = false
            self.vaoArmado = nil
            let n = self.vaoCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
                if let self, self.widthButton.tag == n, self.vaoArmado == nil { self.widthButton.isHidden = true }
            }
        }
        // Alturas do vão: peitoril (janelas) e verga (todos), para cortes e alçados
        let heights: (String, @escaping () -> Void) -> Void = { [weak self] cat, done in
            guard let self else { return }
            // Posição do vão: distância da ombreira à parede de referência (nunca centrar por defeito)
            func paredeRef() {
                guard cat == "janela" || cat == "porta" else { done(); return }
                self.pick("Posição — PAREDE DE REFERÊNCIA", "Aponte a mira à parede perpendicular mais próxima do vão (onde vai encostar o Bosch), a meia altura, e toque em Marcar.", ["Marcar", "Saltar"]) { op in
                    guard op == "Marcar" else { done(); return }
                    parede = self.currentDepthPoint()
                    if let p = parede { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemPurple) }
                    let lidar: String = {
                        guard let w = parede, let d = Self.distAoLongo(jambs.0, jambs.1, w) else { return "" }
                        return "\n\nLiDAR: " + String(format: "%.2f", d).replacingOccurrences(of: ".", with: ",") + " m"
                    }()
                    self.vaoDistArmado = proximoId
                    self.pick("Medir com o Bosch", "Encoste o Bosch a essa parede e meça até à ombreira mais próxima. A medida fica associada ao vão.\(lidar)", ["Continuar"]) { _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                            if self?.vaoDistArmado == proximoId { self?.vaoDistArmado = nil }
                        }
                        done()
                    }
                }
            }
            func verga() {
                self.pick("Altura — VERGA", "Aponte a mira à parede logo acima do vão (verga), não ao vidro nem à folha, e toque em Marcar.", ["Marcar", "Saltar"]) { op in
                    if op == "Marcar" {
                        alturas.1 = self.currentDepthPoint()
                        if let p = alturas.1 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemBlue) }
                    }
                    paredeRef()
                }
            }
            if cat == "janela" {
                self.pick("Altura — PEITORIL", "Aponte a mira ao peitoril (a pedra/parede logo abaixo do vão), não ao vidro, e toque em Marcar. Se a janela vai até ao chão, aponte ao chão junto ao aro.", ["Marcar", "Saltar"]) { op in
                    if op == "Marcar" {
                        alturas.0 = self.currentDepthPoint()
                        if let p = alturas.0 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemBlue) }
                    }
                    verga()
                }
            } else { verga() }
        }
        let twoJambs: (String, String, String) -> Void = { [weak self] cat, tipo, que in
            self?.pick("1/2 — Um lado do \(que)", "Aponte a mira a uma das ombreiras (a meia altura do vão) e toque em Marcar.", ["Marcar"]) { _ in
                guard let self else { return }
                jambs.0 = self.currentDepthPoint()
                if let p = jambs.0 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemGreen) }
                func segundo(_ aviso: String?) {
                    self.pick("2/2 — O outro lado", (aviso.map { $0 + "\n\n" } ?? "") + "Mova o telemóvel até a mira estar na OUTRA ombreira do mesmo vão e toque em Marcar.", ["Marcar"]) { _ in
                        let p2 = self.currentDepthPoint()
                        if let a = jambs.0, let b = p2, hypot(a[0] - b[0], a[2] - b[2]) < 0.25 {
                            segundo("⚠︎ Os dois lados ficaram no mesmo sítio.")
                            return
                        }
                        jambs.1 = p2
                        if let p = p2 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemRed) }
                        heights(cat) { save(cat, tipo, nil, nil) }
                    }
                }
                segundo(nil)
            }
        }
        let doorSwing: (String, String) -> Void = { [weak self] cat, tipo in
            self?.pick("1/2 — Ombreira das DOBRADIÇAS", "Aponte a mira à ombreira onde estão as dobradiças (a meia altura) e toque em Marcar.", ["Marcar"]) { _ in
                guard let self else { return }
                jambs.0 = self.currentDepthPoint()
                if let p = jambs.0 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemGreen) }
                func segundo(_ aviso: String?) {
                    self.pick("2/2 — Ombreira do PUXADOR", (aviso.map { $0 + "\n\n" } ?? "") + "Mova o telemóvel até a mira estar na outra ombreira, do lado do puxador, e toque em Marcar.", ["Marcar"]) { _ in
                        let p2 = self.currentDepthPoint()
                        if let a = jambs.0, let b = p2, hypot(a[0] - b[0], a[2] - b[2]) < 0.25 {
                            segundo("⚠︎ Os dois lados ficaram no mesmo sítio.")
                            return
                        }
                        jambs.1 = p2
                        if let p = p2 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemRed) }
                        heights(cat) {
                            self.pick("A folha abre…", nil, ["Para o meu lado", "Para o lado oposto"]) { ab in
                                save(cat, tipo, nil, ab == "Para o meu lado" ? "para_mim" : "para_longe")
                            }
                        }
                    }
                }
                segundo(nil)
            }
        }
        pick("Marcar vão", "A mira deve estar no centro do vão ou do elemento.", ["Porta", "Janela", "Roupeiro embutido", "Outro elemento"]) { [weak self] cat in
            switch cat {
            case "Porta":
                self?.pick("Tipo de porta", nil, ["1 folha", "2 folhas", "Correr à vista", "Correr embutida", "Sacada", "Vão sem porta"]) { tipo in
                    switch tipo {
                    case "1 folha", "Sacada": doorSwing("porta", tipo)
                    case "2 folhas":
                        self?.pick("1/2 — Um lado do vão", "Aponte a mira a uma das ombreiras (parede ou aro, não ao vidro), a meia altura, e toque em Marcar.", ["Marcar"]) { _ in
                            guard let self else { return }
                            jambs.0 = self.currentDepthPoint()
                            if let p = jambs.0 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemGreen) }
                            self.pick("2/2 — O outro lado", "Aponte à outra ombreira, à mesma altura, e toque em Marcar.", ["Marcar"]) { _ in
                                jambs.1 = self.currentDepthPoint()
                                if let a = jambs.0, let b = jambs.1, abs(a[1] - b[1]) > 0.4 {
                                    self.showToast("⚠︎ As ombreiras ficaram a alturas diferentes — confirme a largura com o Bosch")
                                }
                                if let p = jambs.1 { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemRed) }
                                heights("porta") {
                                    self.pick("As folhas abrem…", nil, ["Para o meu lado", "Para o lado oposto"]) { ab in
                                        save("porta", tipo, nil, ab == "Para o meu lado" ? "para_mim" : "para_longe")
                                    }
                                }
                            }
                        }
                    default: twoJambs("porta", tipo, "vão")
                    }
                }
            case "Janela":
                self?.pick("Tipo de janela", nil, ["Correr", "Batente 1 folha", "Batente 2 folhas", "Basculante", "Fixa"]) { tipo in
                    if tipo == "Batente 1 folha" { doorSwing("janela", tipo) } else { twoJambs("janela", tipo, "vão da janela") }
                }
            case "Roupeiro embutido":
                self?.pick("Portas do roupeiro", nil, ["Correr", "De abrir"]) { tipo in twoJambs("roupeiro", tipo, "roupeiro") }
            default:
                self?.pick("Elemento", nil, ["Lareira", "Escada — sobe para onde aponto", "Escada — desce para onde aponto", "Pilar", "Nicho / courette", "Zona de arrumos / pé-direito baixo"]) { tipo in save("outro", tipo, nil, nil) }
            }
        }
    }

    /// Ponto da superfície no centro do ecrã a partir da profundidade LiDAR (mediana 7x7, confiança alta).
    private static func depthPoint(_ frame: ARFrame) -> SIMD4<Float>? {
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
    private func ancorar(_ p: [Float]?) -> String? {
        guard let p else { return nil }
        var t = matrix_identity_float4x4; t.columns.3 = SIMD4<Float>(p[0], p[1], p[2], 1)
        let a = ARAnchor(name: "ponto", transform: t)
        arView.session.add(anchor: a)
        return a.identifier.uuidString
    }

    private func ancorarPose(_ t: simd_float4x4) -> String {
        let a = ARAnchor(name: "pose", transform: t)
        arView.session.add(anchor: a)
        return a.identifier.uuidString
    }

    /// Depois de uma medida livre: associar a um vão (se a largura bate) ou marcar as pontas na nuvem.
    private func perguntarMedida(_ id: String, _ m: Double) {
        guard presentedViewController == nil, let handler else { return }
        let txt = String(format: "%.3f", m).replacingOccurrences(of: ".", with: ",")
        let marcar: () -> Void = { [weak self] in
            guard let self else { return }
            self.pick("\(id) — 1/2: onde ENCOSTOU o Bosch", "Aponte a mira ao ponto de onde mediu (traseira do Bosch) e toque em Marcar.", ["Marcar", "Saltar"]) { op in
                guard op == "Marcar" else { return }
                let a = self.currentDepthPoint()
                if let p = a { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemYellow) }
                self.pick("\(id) — 2/2: onde BATEU o laser", "Aponte a mira ao ponto vermelho do laser e toque em Marcar.", ["Marcar", "Saltar"]) { op2 in
                    let b = op2 == "Marcar" ? self.currentDepthPoint() : nil
                    if let p = b { self.addMarker(SIMD3<Float>(p[0], p[1], p[2]), color: .systemYellow) }
                    let ia = self.ancorar(a), ib = self.ancorar(b)
                    self.queue.async {
                        handler.editMark(id) { mk in
                            mk.pontaA = a; mk.pontaB = b
                            var an = mk.ancoras ?? [:]; if let ia { an["A"] = ia }; if let ib { an["B"] = ib }; mk.ancoras = an
                        }
                    }
                    if let a, let b {
                        let d = simd_distance(SIMD3<Float>(a[0], a[1], a[2]), SIMD3<Float>(b[0], b[1], b[2]))
                        self.showToast("\(id): Bosch \(txt) · LiDAR " + String(format: "%.3f", d).replacingOccurrences(of: ".", with: ","))
                    }
                }
            }
        }
        if let c = vaosLidar.filter({ abs($0.w - m) <= 0.06 && !vaosLigados.contains($0.id) }).min(by: { abs($0.w - m) < abs($1.w - m) }) {
            let w = String(format: "%.3f", c.w).replacingOccurrences(of: ".", with: ",")
            pick("\(id) = \(txt) m", "É a largura de \(c.id) (\(c.desc), LiDAR \(w) m)?", ["Sim, é a largura de \(c.id)", "Não — marcar as pontas", "Saltar"]) { [weak self] op in
                guard let self else { return }
                if op.hasPrefix("Sim") {
                    self.vaosLigados.insert(c.id)
                    self.queue.async { handler.editMark(id) { mk in mk.tipo = "largura_vao"; mk.vao = c.id } }
                    self.showToast("\(id) associada a \(c.id)")
                } else if op.hasPrefix("Não") { marcar() }
            }
        } else {
            pick("\(id) = \(txt) m", "Marcar na nuvem onde foi tirada esta medida? Fica visível nas paredes do visualizador 3D.", ["Marcar as pontas", "Saltar"]) { op in
                if op == "Marcar as pontas" { marcar() }
            }
        }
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

    private func currentDepthPoint() -> [Float]? {
        guard let f = arView.session.currentFrame, let p = Self.depthPoint(f) else { return nil }
        return [p.x, p.y, p.z]
    }

    private func addMarker(_ p: SIMD3<Float>, color: UIColor = .systemOrange) {
        let anchor = AnchorEntity(world: p)
        let ball = ModelEntity(mesh: .generateSphere(radius: 0.035), materials: [UnlitMaterial(color: color)])
        anchor.addChild(ball)
        arView.scene.addAnchor(anchor)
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
        // Bússola do iPhone: o eixo -Z do mundo aponta para o norte (a planta sai com a seta do norte).
        config.worldAlignment = .gravityAndHeading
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
        crosshair.isHidden = false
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

        var vc = UIButton.Configuration.filled(); vc.title = "Marcar vão"; vc.cornerStyle = .capsule
        vc.image = UIImage(systemName: "door.left.hand.open"); vc.imagePadding = 6; vc.baseBackgroundColor = .systemOrange
        vaoButton.configuration = vc
        vaoButton.addTarget(self, action: #selector(vaoTapped), for: .touchUpInside)
        var mc = UIButton.Configuration.gray(); mc.cornerStyle = .capsule; mc.title = "Bosch: medida livre"
        modeButton.configuration = mc
        modeButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.modoPontas.toggle(); self.proximaPonta = "A"; self.refreshModeButton()
        }, for: .touchUpInside)
        modeButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(modeButton)
        var wbc = UIButton.Configuration.filled(); wbc.cornerStyle = .capsule; wbc.baseBackgroundColor = .systemYellow
        wbc.baseForegroundColor = .black; wbc.title = "Medir largura"
        widthButton.configuration = wbc
        widthButton.isHidden = true
        widthButton.translatesAutoresizingMaskIntoConstraints = false
        widthButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.vaoArmado = "V\(self.widthButton.tag)"
            var c = self.widthButton.configuration
            c?.title = "Dispare o Bosch: largura de \(self.vaoArmado ?? "")"
            self.widthButton.configuration = c
        }, for: .touchUpInside)
        view.addSubview(widthButton)
        var cvc = UIButton.Configuration.gray(); cvc.cornerStyle = .capsule; cvc.title = "Cobertura"
        cvc.image = UIImage(systemName: "map"); cvc.imagePadding = 6
        coverButton.configuration = cvc
        coverButton.translatesAutoresizingMaskIntoConstraints = false
        coverButton.addAction(UIAction { [weak self] _ in self?.showCoverage() }, for: .touchUpInside)
        view.addSubview(coverButton)

        let bottom = UIStackView(arrangedSubviews: [vaoButton, pauseButton, finishButton])
        bottom.spacing = 10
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
            modeButton.topAnchor.constraint(equalTo: laserButton.bottomAnchor, constant: 8),
            widthButton.bottomAnchor.constraint(equalTo: legend.topAnchor, constant: -10),
            widthButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            modeButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            coverButton.topAnchor.constraint(equalTo: modeButton.bottomAnchor, constant: 8),
            coverButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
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

    private func showCoverage() {
        guard let handler else { return }
        let cam = arView.session.currentFrame?.camera.transform
        coverButton.isEnabled = false
        showToast("A preparar o mapa de cobertura…")
        queue.async {
            let pts = handler.cloud.snapshotWorld()
            let res = CoverageMap.compute(points: pts, camera: cam)
            DispatchQueue.main.async {
                self.coverButton.isEnabled = true
                guard let res else { self.showToast("Ainda há poucos pontos."); return }
                let vc = CoverageViewController(result: res)
                vc.modalPresentationStyle = .pageSheet
                self.present(vc, animated: true)
            }
        }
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
                for m in handler.marks { bosch.append("\(m.id) " + String(format: "%.3f", m.metros).replacingOccurrences(of: ".", with: ",")) }
                let df = DateFormatter(); df.locale = Locale(identifier: "pt_PT"); df.dateFormat = "dd/MM/yyyy HH:mm"
                let titulo = "Nuvem 3D — \(folder.lastPathComponent)"
                let sub = "\(formatCount(cad.0.count)) pontos · \(df.string(from: Date())) · metros · mesmas coordenadas do nuvem_CAD.las"
                do {
                    try AnchoredCloud.writeViewer(cad.0, cad.1, template: tpl, titulo: titulo, subtitulo: sub,
                                                  bosch: bosch.isEmpty ? "Sem medidas Bosch." : bosch.joined(separator: " · "),
                                                  malha: AnchoredCloud.meshForViewer(meshes),
                                                  medidas: cloud.boschForViewer(handler.marks, anchors: anchors), to: html)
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
            Levantamento em nuvem - LiDAR iPhone (v3.2, posicao dos vaos a parede de referencia, nome do projeto, pontos ancorados, malha no visualizador, medidas Bosch nas paredes, mapa de cobertura, vaos marcados, nuvem ancorada, profundidade 0,5-3,5 m, calibracao +1,7 cm por superficie, repassagens nao gravadas)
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
                self.pedirNome(result) { self.share($0) }
            }
        }
    }

    /// No fim: nome do projeto (fica em projeto.txt e no título do visualizador 3D).
    private func pedirNome(_ result: ExportResult, then: @escaping (ExportResult) -> Void) {
        let a = UIAlertController(title: "Nome do levantamento", message: "Por exemplo: Moradia Silva — rés-do-chão", preferredStyle: .alert)
        a.addTextField { tf in tf.placeholder = "Projeto / piso"; tf.autocapitalizationType = .sentences; tf.clearButtonMode = .whileEditing }
        a.addAction(UIAlertAction(title: "Saltar", style: .cancel) { _ in then(result) })
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { _ in
            let nome = (a.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !nome.isEmpty else { then(result); return }
            let folder = result.folder
            DispatchQueue.global(qos: .userInitiated).async {
                try? nome.write(to: folder.appendingPathComponent("projeto.txt"), atomically: true, encoding: .utf8)
                let html = folder.appendingPathComponent("nuvem_3D.html")
                if var h = try? String(contentsOf: html, encoding: .utf8) {
                    h = h.replacingOccurrences(of: "Nuvem 3D — \(folder.lastPathComponent)", with: "Nuvem 3D — \(nome)")
                    try? h.write(to: html, atomically: true, encoding: .utf8)
                }
                let zip = (try? SurveyFolders.zip(folder)) ?? result.zip
                let r = ExportResult(folder: folder, files: result.files, zip: zip, summary: result.summary)
                DispatchQueue.main.async { then(r) }
            }
        })
        present(a, animated: true)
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
