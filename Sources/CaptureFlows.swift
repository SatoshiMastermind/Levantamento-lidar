import UIKit
import ARKit
import CoreImage
import ImageIO
import simd

/// Vão em marcação (passos guiados).
struct VaoDraft {
    enum Passo { case ombreira1, ombreira2, peitoril, verga, parede }
    let id: String
    let categoria: String        // porta, janela, portao, roupeiro
    var passos: [Passo]
    var indice = 0
    var ponto: [Float]?
    var pose: simd_float4x4
    var timestamp: TimeInterval
    var jpeg: Data?
    var jambs: ([Float]?, [Float]?) = (nil, nil)
    var peitoril: [Float]?
    var verga: [Float]?
    var parede: [Float]?
    var medidas: [String] = []   // medidas Bosch tiradas durante o fluxo
}

/// Elemento em marcação (pilar, quadro, viga…): um ou mais pontos.
struct ElementoDraft {
    let nome: String
    let total: Int               // 0 = os que forem precisos
    var pontos: [[Float]] = []
    var pose: simd_float4x4
    var timestamp: TimeInterval
    var jpeg: Data?
}

struct VaoResumo { let id: String; let categoria: String; let largura: Double }

private func virgula(_ v: Double, _ casas: Int = 3) -> String {
    String(format: "%.\(casas)f", v).replacingOccurrences(of: ".", with: ",")
}

extension PointCloudViewController {

    // MARK: - Painéis

    func showPanel(_ p: PainelView) {
        panel?.removeFromSuperview()
        panel = p
        bottomBar.isHidden = true
        p.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(p)
        NSLayoutConstraint.activate([
            p.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            p.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            p.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            p.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.62)
        ])
    }

    func closePanel() {
        panel?.removeFromSuperview()
        panel = nil
        bottomBar.isHidden = false
    }

    private func jpegAtual(_ frame: ARFrame) -> Data? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CIContext().jpegRepresentation(of: CIImage(cvPixelBuffer: frame.capturedImage), colorSpace: cs,
                                             options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8])
    }

    private func colunas(_ t: simd_float4x4) -> [[Float]] {
        [t.columns.0, t.columns.1, t.columns.2, t.columns.3].map { [$0.x, $0.y, $0.z, $0.w] }
    }

    // MARK: - Marcar

    func marcarTapped() {
        let p = PainelView()
        p.add(Tema.titulo("O que vai marcar?"))
        p.add(Tema.nota("Aponte a mira ao centro do vão ou do elemento."))
        p.add(Tema.nota("Vãos"))
        p.grelha(["Porta", "Janela", "Portão", "Roupeiro"], colunas: 2) { [weak self] t in
            let cat = ["Porta": "porta", "Janela": "janela", "Portão": "portao", "Roupeiro": "roupeiro"][t] ?? "porta"
            self?.startVao(cat)
        }
        p.add(Tema.nota("Estrutura"))
        p.grelha(["Pilar", "Viga", "Parede curva", "Degrau sobe", "Degrau desce", "Rampa", "Ressalto teto", "Vão de escada", "Escada", "Claraboia", "Lareira", "Outro"], colunas: 3) { [weak self] t in
            self?.startElemento(t)
        }
        p.add(Tema.nota("Instalações e mobiliário fixo"))
        p.grelha(["Quadro elétrico", "AC parede", "AC teto", "Armário", "Loiças WC", "Balcão"], colunas: 3) { [weak self] t in
            self?.startElemento(t)
        }
        p.botao("Cancelar") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    // MARK: - Vãos (passos guiados)

    func startVao(_ categoria: String) {
        guard let frame = arView.session.currentFrame else { return }
        var passos: [VaoDraft.Passo] = [.ombreira1, .ombreira2]
        if categoria == "janela" { passos.append(.peitoril) }
        passos.append(.verga)
        if categoria != "roupeiro" { passos.append(.parede) }
        draft = VaoDraft(id: "V\(vaoCount + 1)", categoria: categoria, passos: passos,
                         ponto: currentDepthPoint(), pose: frame.camera.transform,
                         timestamp: frame.timestamp, jpeg: jpegAtual(frame))
        showPasso()
    }

    private func textoPasso(_ passo: VaoDraft.Passo, _ cat: String) -> (String, String) {
        switch passo {
        case .ombreira1:
            if cat == "porta" { return ("Ombreira das dobradiças", "Aponte ao aro do lado das dobradiças, a meia altura, e toque em Marcar.") }
            if cat == "janela" { return ("Uma ombreira", "Aponte à parede ou ao aro, não ao vidro. Se for de batente, comece pelo lado das dobradiças.") }
            return ("Uma ombreira", "Aponte a um dos lados do vão, a meia altura, e toque em Marcar.")
        case .ombreira2:
            return ("Outra ombreira", "Aponte ao outro lado, à mesma altura. Pode também medir a largura com o Bosch: fica logo associada.")
        case .peitoril:
            return ("Peitoril", "Aponte à parede ou pedra por baixo do vão. Se for até ao chão, aponte ao chão junto ao aro.")
        case .verga:
            return ("Verga", "Aponte à parede logo acima do vão, não à folha nem ao vidro.")
        case .parede:
            return ("Parede de referência", "Aponte à parede perpendicular mais próxima e toque em Marcar. Depois meça com o Bosch dessa parede até à ombreira.")
        }
    }

    private func showPasso(aviso: String? = nil) {
        guard let d = draft else { return }
        guard d.indice < d.passos.count else { showFolha(); return }
        let (t, texto) = textoPasso(d.passos[d.indice], d.categoria)
        let p = PainelView()
        p.add(Tema.nota("\(d.id) · \(d.categoria == "portao" ? "portão" : d.categoria) · passo \(d.indice + 1) de \(d.passos.count)"))
        let bar = UIProgressView(progressViewStyle: .default)
        bar.progressTintColor = Tema.laranja
        bar.progress = Float(d.indice + 1) / Float(d.passos.count)
        p.add(bar)
        p.add(Tema.titulo(t))
        p.add(Tema.nota(texto))
        if let aviso { let l = Tema.nota(aviso); l.textColor = .systemYellow; p.add(l) }
        let jaMarcouParede = d.passos[d.indice] == .parede && d.parede != nil
        if jaMarcouParede {
            p.botao("Seguinte (dispare o Bosch antes)", cheio: true) { [weak self] in self?.avancar() }
        } else {
            p.botao("Marcar", cheio: true) { [weak self] in self?.marcarPasso() }
        }
        let row = UIStackView()
        row.spacing = 8
        row.distribution = .fillEqually
        let saltar = UIButton(type: .system)
        saltar.configuration = Tema.botao("Saltar", cheio: false)
        saltar.addAction(UIAction { [weak self] _ in self?.avancar() }, for: .touchUpInside)
        let cancelar = UIButton(type: .system)
        cancelar.configuration = Tema.botao("Cancelar", cheio: false)
        cancelar.addAction(UIAction { [weak self] _ in self?.cancelarVao() }, for: .touchUpInside)
        row.addArrangedSubview(saltar)
        row.addArrangedSubview(cancelar)
        p.add(row)
        showPanel(p)
    }

    private func marcarPasso() {
        guard var d = draft, d.indice < d.passos.count else { return }
        guard let ponto = currentDepthPoint() else { showPasso(aviso: "Sem profundidade nesse ponto (vidro?). Aponte à parede ou ao aro."); return }
        switch d.passos[d.indice] {
        case .ombreira1:
            d.jambs.0 = ponto; addMarker(ponto, color: .systemGreen)
        case .ombreira2:
            if let a = d.jambs.0, hypot(a[0] - ponto[0], a[2] - ponto[2]) < 0.25 {
                showPasso(aviso: "Os dois lados ficaram no mesmo sítio."); return
            }
            d.jambs.1 = ponto; addMarker(ponto, color: .systemRed)
        case .peitoril:
            d.peitoril = ponto; addMarker(ponto, color: .systemBlue)
        case .verga:
            d.verga = ponto; addMarker(ponto, color: .systemBlue)
        case .parede:
            d.parede = ponto; addMarker(ponto, color: .systemPurple)
            draft = d
            haptic.notificationOccurred(.success)
            var aviso = "Parede marcada. Meça com o Bosch dessa parede até à ombreira."
            if let w = d.parede, let dist = Self.distAoLongo(d.jambs.0, d.jambs.1, w) { aviso += " LiDAR: \(virgula(dist, 2)) m." }
            showPasso(aviso: aviso)
            return
        }
        draft = d
        haptic.notificationOccurred(.success)
        avancar()
    }

    private func avancar() {
        draft?.indice += 1
        showPasso()
    }

    private func cancelarVao() {
        if let d = draft, let handler {
            let ids = d.medidas
            queue.async { for id in ids { handler.editMark(id) { m in m.tipo = "livre"; m.vao = nil } } }
        }
        draft = nil
        closePanel()
    }

    /// Último passo: só um toque sobre a folha.
    private func showFolha() {
        guard let d = draft else { return }
        let opcoes: [String]
        switch d.categoria {
        case "porta": opcoes = ["1 folha, abre para cá", "1 folha, abre para lá", "2 folhas, para cá", "2 folhas, para lá", "Correr", "Sem porta"]
        case "janela": opcoes = ["Correr", "Batente 1, para cá", "Batente 2, para cá", "Basculante", "Fixa"]
        case "portao": opcoes = ["De abrir", "De correr", "Seccionado"]
        default: opcoes = ["Portas de correr", "Portas de abrir"]
        }
        let p = PainelView()
        p.add(Tema.titulo(d.categoria == "janela" ? "Que janela é?" : "Como abre?"))
        p.add(Tema.nota("«Para cá» é para o lado onde está agora."))
        p.grelha(opcoes, colunas: 2) { [weak self] op in self?.guardarVao(op) }
        p.botao("Decidir depois") { [weak self] in self?.guardarVao("Por definir") }
        showPanel(p)
    }

    private func guardarVao(_ opcao: String) {
        guard let d = draft, let handler else { return }
        draft = nil
        var tipo = opcao
        var abre: String? = nil
        if opcao.hasSuffix("para cá") { abre = "para_mim" }
        if opcao.hasSuffix("para lá") { abre = "para_longe" }
        if opcao.hasPrefix("1 folha") { tipo = "1 folha" }
        if opcao.hasPrefix("2 folhas") { tipo = "2 folhas" }
        if opcao.hasPrefix("Batente 1") { tipo = "Batente 1 folha" }
        if opcao.hasPrefix("Batente 2") { tipo = "Batente 2 folhas" }
        vaoCount += 1
        var v = VaoMark(id: d.id, categoria: d.categoria, tipo: tipo, dobradica: nil, abre: abre, ponto: d.ponto,
                        poseColunas: colunas(d.pose), foto: "vao_\(d.id).jpg", anchorId: nil, timestamp: d.timestamp, larguraBosch: nil)
        v.dobradicaPonto = d.jambs.0
        v.ombreiraPonto = d.jambs.1
        v.peitorilPonto = d.peitoril
        v.vergaPonto = d.verga
        v.paredeRefPonto = d.parede
        if let w = d.parede { v.distanciaParedeLiDAR = Self.distAoLongo(d.jambs.0, d.jambs.1, w) }
        var an: [String: String] = ["pose": ancorarPose(d.pose)]
        if let id = ancorar(d.ponto) { an["ponto"] = id }
        if let id = ancorar(d.jambs.0) { an["dobradica"] = id }
        if let id = ancorar(d.jambs.1) { an["ombreira"] = id }
        if let id = ancorar(d.peitoril) { an["peitoril"] = id }
        if let id = ancorar(d.verga) { an["verga"] = id }
        if let id = ancorar(d.parede) { an["parede"] = id }
        v.ancoras = an
        var largura = 0.0
        if let a = d.jambs.0, let b = d.jambs.1 {
            largura = Double(hypot(a[0] - b[0], a[2] - b[2]))
            v.larguraLiDAR = largura
        }
        vaosFeitos.append(VaoResumo(id: d.id, categoria: d.categoria, largura: largura))
        let jpeg = d.jpeg
        queue.async { handler.addVao(v, jpeg: jpeg) }
        closePanel()
        showToast("\(d.id) registado")
    }

    // MARK: - Elementos

    func startElemento(_ nome: String) {
        guard let frame = arView.session.currentFrame else { return }
        let pontos: [String: Int] = ["Pilar": 3, "Armário": 3, "Balcão": 3, "Vão de escada": 3, "Claraboia": 3, "Parede curva": 0, "Outro": 0,
                                     "AC teto": 1, "Loiças WC": 1]
        elemento = ElementoDraft(nome: nome, total: pontos[nome] ?? 2, pose: frame.camera.transform,
                                 timestamp: frame.timestamp, jpeg: jpegAtual(frame))
        showElemento()
    }

    private func ajuda(_ nome: String) -> String {
        switch nome {
        case "Pilar": return "Retangular: três cantos à vista. Redondo: três pontos à volta."
        case "Quadro elétrico", "AC parede": return "Dois pontos: canto inferior esquerdo e canto superior direito. Fica o tamanho e a altura ao chão."
        case "Armário", "Balcão": return "Três cantos: os dois da frente e um do fundo ou do topo."
        case "AC teto", "Loiças WC": return "Um ponto sobre a peça."
        case "Parede curva": return "Pontos na base da curva, do início ao fim. Três no mínimo."
        case "Viga": return "As duas pontas da viga, pela face de baixo."
        case "Degrau sobe", "Degrau desce", "Ressalto teto": return "Duas pontas da aresta."
        case "Rampa": return "Início e fim da rampa."
        case "Vão de escada", "Claraboia": return "Três cantos da abertura."
        case "Lareira": return "Os dois lados da boca."
        case "Escada": return "Arranque e chegada do lanço."
        default: return "Marque os pontos que precisar e toque em Guardar."
        }
    }

    private func showElemento(aviso: String? = nil) {
        guard let e = elemento else { return }
        let p = PainelView()
        let conta = e.total > 0 ? "ponto \(min(e.pontos.count + 1, e.total)) de \(e.total)" : "\(e.pontos.count) pontos"
        p.add(Tema.nota(conta))
        p.add(Tema.titulo(e.nome))
        p.add(Tema.nota(ajuda(e.nome)))
        if let aviso { let l = Tema.nota(aviso); l.textColor = .systemYellow; p.add(l) }
        p.botao("Marcar ponto", cheio: true) { [weak self] in
            guard let self, self.elemento != nil else { return }
            guard let q = self.currentDepthPoint() else { self.showElemento(aviso: "Sem profundidade nesse ponto."); return }
            self.elemento?.pontos.append(q)
            self.addMarker(q, color: .systemTeal)
            self.haptic.notificationOccurred(.success)
            if let e = self.elemento, e.total > 0, e.pontos.count >= e.total { self.guardarElemento() } else { self.showElemento() }
        }
        if !e.pontos.isEmpty { p.botao("Guardar com \(e.pontos.count)") { [weak self] in self?.guardarElemento() } }
        p.botao("Cancelar") { [weak self] in self?.elemento = nil; self?.closePanel() }
        showPanel(p)
    }

    private func guardarElemento() {
        guard let e = elemento, let handler else { return }
        elemento = nil
        vaoCount += 1
        let id = "V\(vaoCount)"
        var v = VaoMark(id: id, categoria: "outro", tipo: e.nome, dobradica: nil, abre: nil, ponto: e.pontos.first,
                        poseColunas: colunas(e.pose), foto: "vao_\(id).jpg", anchorId: nil, timestamp: e.timestamp, larguraBosch: nil)
        v.pontos = e.pontos
        var an: [String: String] = ["pose": ancorarPose(e.pose)]
        for (k, q) in e.pontos.enumerated() { if let a = ancorar(q) { an["p\(k)"] = a } }
        v.ancoras = an
        let jpeg = e.jpeg
        queue.async { handler.addVao(v, jpeg: jpeg) }
        closePanel()
        showToast("\(id): \(e.nome) registado")
    }

    // MARK: - Bosch

    /// Cada medida fica logo identificada: pelo passo em curso ou pela pergunta "A que se refere?".
    func boschMeasured(_ m: Double) {
        guard let handler else { return }
        boschCount += 1
        let id = "M\(boschCount)"
        var tipo = "livre"
        var vao: String? = nil
        var perguntar = false
        if let a = armado {
            tipo = a.tipo; vao = a.vao; armado = nil
        } else if let d = draft {
            vao = d.id
            let passo = d.indice < d.passos.count ? d.passos[d.indice] : .parede
            switch passo {
            case .parede: tipo = "distancia_parede"
            case .peitoril, .verga: tipo = "altura_vao"
            default: tipo = "largura_vao"
            }
            draft?.medidas.append(id)
        } else {
            perguntar = panel == nil && presentedViewController == nil
        }
        queue.async { handler.addLaser(m, tipo: tipo, vao: vao) }
        if tipo == "pe_direito" {
            peMedidas.append((divisaoNome, m))
            refreshPe()
        }
        if tipo == "livre" { medidasLivres.insert(id) }
        if perguntar { perguntarMedida(id, m) } else { showToast("\(id): \(virgula(m)) m registado") }
    }

    private func etiquetar(_ id: String, tipo: String, vao: String?) {
        guard let handler else { return }
        medidasLivres.remove(id)
        queue.async { handler.editMark(id) { mk in mk.tipo = tipo; mk.vao = vao } }
    }

    private func perguntarMedida(_ id: String, _ m: Double) {
        let p = PainelView()
        p.add(Tema.titulo("\(id)  ·  \(virgula(m)) m", size: 30))
        p.add(Tema.nota("A que se refere?"))
        if let c = vaosFeitos.filter({ abs($0.largura - m) <= 0.06 }).min(by: { abs($0.largura - m) < abs($1.largura - m) }) {
            p.botao("Largura de \(c.id) (LiDAR \(virgula(c.largura, 2)))", cheio: true) { [weak self] in
                self?.etiquetar(id, tipo: "largura_vao", vao: c.id); self?.closePanel()
            }
        }
        p.botao("Largura ou comprimento da divisão") { [weak self] in
            self?.etiquetar(id, tipo: "divisao", vao: nil); self?.marcarPontas(id, m)
        }
        p.botao("Pé-direito") { [weak self] in
            guard let self else { return }
            self.etiquetar(id, tipo: "pe_direito", vao: nil)
            self.peMedidas.append((self.divisaoNome, m))
            self.refreshPe()
            self.closePanel()
        }
        if !vaosFeitos.isEmpty {
            p.botao("Largura de um vão") { [weak self] in self?.escolherVao(id, tipo: "largura_vao") }
            p.botao("Distância de um vão à parede") { [weak self] in self?.escolherVao(id, tipo: "distancia_parede") }
        }
        p.botao("Outra: marcar as pontas") { [weak self] in self?.marcarPontas(id, m) }
        p.botao("Decidir depois") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    private func escolherVao(_ id: String, tipo: String) {
        let p = PainelView()
        p.add(Tema.titulo("Que vão?"))
        p.grelha(vaosFeitos.map { "\($0.id) \($0.categoria == "portao" ? "portão" : $0.categoria)" }, colunas: 2) { [weak self] t in
            let v = String(t.split(separator: " ").first ?? "")
            self?.etiquetar(id, tipo: tipo, vao: v)
            self?.closePanel()
        }
        p.botao("Cancelar") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    /// Onde foi tirada a medida: encosto do Bosch e ponto do laser.
    private func marcarPontas(_ id: String, _ m: Double, a: [Float]? = nil) {
        let p = PainelView()
        p.add(Tema.titulo(a == nil ? "Onde encostou o Bosch?" : "Onde bateu o laser?"))
        p.add(Tema.nota("\(id) · \(virgula(m)) m. Aponte a mira e toque em Marcar."))
        p.botao("Marcar", cheio: true) { [weak self] in
            guard let self, let q = self.currentDepthPoint() else { return }
            self.addMarker(q, color: .systemYellow)
            guard let a else { self.marcarPontas(id, m, a: q); return }
            let ia = self.ancorar(a), ib = self.ancorar(q)
            self.medidasLivres.remove(id)
            if let handler = self.handler {
                self.queue.async {
                    handler.editMark(id) { mk in
                        mk.pontaA = a; mk.pontaB = q
                        var an = mk.ancoras ?? [:]
                        if let ia { an["A"] = ia }
                        if let ib { an["B"] = ib }
                        mk.ancoras = an
                    }
                }
            }
            self.closePanel()
        }
        p.botao("Saltar") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    // MARK: - Divisão, pé-direito e notas

    func divisaoTapped() {
        guard draft == nil, elemento == nil else { return }
        let p = PainelView()
        p.add(Tema.titulo("Em que divisão está?"))
        p.grelha(["Sala", "Cozinha", "Quarto", "WC", "Despensa", "Arrumos", "Hall", "Corredor", "Escritório", "Garagem", "Varanda", "Loja", "Armazém", "Sala de clientes", "Outra"], colunas: 3) { [weak self] nome in
            self?.entrarDivisao(nome)
        }
        p.botao("Cancelar") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    private func entrarDivisao(_ base: String) {
        closePanel()
        guard let handler, let frame = arView.session.currentFrame else { return }
        let t = frame.camera.transform
        let pos: [Float] = [t.columns.3.x, t.columns.3.y, t.columns.3.z]
        let timestamp = frame.timestamp
        let ancora = ancorar(pos)
        queue.async {
            let n = handler.divisoes.filter { $0.nome == base || $0.nome.hasPrefix(base + " ") }.count
            let nome = n == 0 ? base : "\(base) \(n + 1)"
            handler.addDivisao(Divisao(nome: nome, ponto: pos, timestamp: timestamp, ancora: ancora))
            DispatchQueue.main.async {
                self.divisaoNome = nome
                var c = Tema.botao("\(nome)  ›", cheio: true)
                c.buttonSize = .medium
                self.divisaoButton.configuration = c
            }
        }
    }

    func peDireitoTapped() {
        guard draft == nil, elemento == nil else { return }
        let p = PainelView()
        p.add(Tema.titulo("Pé-direito"))
        p.add(Tema.nota("Campo à parte. Junte uma medida por cada altura diferente."))
        for m in peMedidas {
            p.add(Tema.titulo("\(m.divisao.isEmpty ? "Geral" : m.divisao):  \(virgula(m.metros)) m", size: 18))
        }
        p.botao("Medir com o Bosch (do chão ao teto)", cheio: true) { [weak self] in
            guard let self else { return }
            self.armado = ("pe_direito", nil)
            self.closePanel()
            self.showToast("Dispare o Bosch: pé-direito")
        }
        p.botao("Voltar") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    func refreshPe() {
        guard let ultimo = peMedidas.last else { return }
        let outras = Set(peMedidas.map { Int(($0.metros * 50).rounded()) }).count - 1
        peButton.configuration = Tema.chip("Pé-direito \(virgula(ultimo.metros, 2)) m\(outras > 0 ? " +\(outras)" : "")  ›")
    }

    func notaTapped() {
        guard let handler, let frame = arView.session.currentFrame else { return }
        let ponto = currentDepthPoint()
        let pose = frame.camera.transform
        let jpeg = jpegAtual(frame)
        let a = UIAlertController(title: "Nota", message: "Escreva ou dite (microfone do teclado): contador, ponto de água, vitrine…", preferredStyle: .alert)
        a.addTextField { tf in tf.autocapitalizationType = .sentences; tf.clearButtonMode = .whileEditing }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { [weak self] _ in
            guard let self else { return }
            self.notaCount += 1
            let id = "N\(self.notaCount)"
            var nota = Nota(id: id, texto: a.textFields?.first?.text ?? "", ponto: ponto, poseColunas: self.colunas(pose),
                            foto: "nota_\(id).jpg", divisao: self.divisaoNome.isEmpty ? nil : self.divisaoNome)
            var an: [String: String] = ["pose": self.ancorarPose(pose)]
            if let q = self.ancorar(ponto) { an["ponto"] = q }
            nota.ancoras = an
            self.addMarker(ponto, color: .white)
            self.queue.async { handler.addNota(nota, jpeg: jpeg) }
            self.showToast("\(id) guardada")
        })
        present(a, animated: true)
    }
}
