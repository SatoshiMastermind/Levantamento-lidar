import UIKit
import ARKit
import RealityKit
import simd

/// Vão em marcação: um ponto na ombreira esquerda e depois uma medida por passo.
struct VaoDraft {
    enum Passo: CaseIterable {
        case ombreira, largura, altura, peitoril, distEsq, distDir, espessura

        /// Tipo gravado na medida Bosch.
        var tipo: String {
            switch self {
            case .ombreira, .largura: return "largura_vao"
            case .altura: return "altura_vao"
            case .peitoril: return "peitoril"
            case .distEsq: return "distancia_esq"
            case .distDir: return "distancia_dir"
            case .espessura: return "espessura"
            }
        }

        var nome: String {
            switch self {
            case .ombreira, .largura: return "Largura"
            case .altura: return "Altura"
            case .peitoril: return "Peitoril"
            case .distEsq: return "Distância à esquerda"
            case .distDir: return "Distância à direita"
            case .espessura: return "Espessura da parede"
            }
        }

        var limites: (Double, Double) {
            switch self {
            case .ombreira, .largura: return (0.2, 15)
            case .altura: return (0.3, 6)
            case .peitoril: return (-0.001, 3)
            case .distEsq, .distDir: return (-0.001, 40)
            case .espessura: return (0.03, 1.5)
            }
        }

        var atalhos: [String] {
            switch self {
            case .peitoril: return ["Até ao chão", "0,90", "1,00"]
            case .espessura: return ["0,10", "0,15", "0,30", "0,40"]
            case .distEsq, .distDir: return ["Junto ao canto"]
            default: return []
            }
        }

        static func de(_ tipo: String) -> Passo? { allCases.first { $0 != .ombreira && $0.tipo == tipo } }

        static func passos(_ categoria: String) -> [Passo] {
            switch categoria {
            case "janela": return [.ombreira, .largura, .altura, .peitoril, .distEsq, .distDir, .espessura]
            case "roupeiro": return [.ombreira, .largura, .altura]
            default: return [.ombreira, .largura, .altura, .espessura]
            }
        }
    }

    let id: String
    let categoria: String        // porta, janela, portao, roupeiro
    var passos: [Passo]
    var indice = 0
    var ponto: [Float]?
    var pose: simd_float4x4
    var timestamp: TimeInterval
    var jpeg: Data?
    var bosch: [Passo: Double] = [:]
    var escritos: [Passo: Double] = [:]
    var larguraPosicao: Double?  // estimativa: distância do iPhone ao ponto marcado
    var medidas: [String] = []   // medidas Bosch tiradas durante o fluxo
    var abertura = "Por definir"
    var foraDaParede = false

    var atual: Passo? { indice < passos.count ? passos[indice] : nil }
    func valor(_ p: Passo) -> Double? { bosch[p] ?? escritos[p] }
}

struct VaoResumo { let id: String; let categoria: String; let largura: Double }

func nomeCategoria(_ c: String) -> String { c == "portao" ? "portão" : c }

extension PointCloudViewController {

    // MARK: - Vãos

    func startVao(_ categoria: String) {
        guard let frame = arView.session.currentFrame else { return }
        armado = nil
        bolasAtuais = []
        draft = VaoDraft(id: "V\(vaoCount + 1)", categoria: categoria, passos: VaoDraft.Passo.passos(categoria),
                         ponto: nil, pose: frame.camera.transform,
                         timestamp: frame.timestamp, jpeg: jpegAtual(frame))
        showPasso()
    }

    private func textoPasso(_ passo: VaoDraft.Passo, _ cat: String) -> (String, String) {
        let bosch = "Meça com o medidor, escolha ou escreva."
        switch passo {
        case .ombreira:
            return ("Aponte ao lado ESQUERDO", cat == "janela" ? "Visto de frente. Ao aro, não ao vidro." : "Visto de frente. Ao aro.")
        case .largura:
            return ("Meça a largura", "Encoste o fundo do medidor a um lado e carregue no botão dele.")
        case .altura:
            return (cat == "janela" ? "Altura da janela" : "Altura do vão", cat == "janela" ? "Do peitoril até cima. " + bosch : bosch)
        case .peitoril:
            return ("Altura do peitoril", "Do chão até à parte de baixo da janela.")
        case .distEsq:
            return ("Distância à ESQUERDA", "Do lado esquerdo do vão até ao canto da parede.")
        case .distDir:
            return ("Distância à DIREITA", "Do lado direito do vão até ao canto da parede.")
        case .espessura:
            return ("Espessura da parede", "Meça na ombreira, se conseguir.")
        }
    }

    func showPasso(aviso: String? = nil) {
        guard let d = draft else { return }
        guard let passo = d.atual else { showFolha(); return }
        let (t, texto) = textoPasso(passo, d.categoria)
        let p = PainelView()
        p.add(indicadorPassos(1))
        p.add(Tema.nota("\(d.id) · \(nomeCategoria(d.categoria)) · \(d.indice + 1) de \(d.passos.count)"))
        p.add(Tema.titulo(t))
        p.add(Tema.nota(texto))
        if let l = d.valor(.largura), passo == .ombreira { p.add(Tema.nota("Largura já registada: \(virgula(l)) m")) }
        if let atual = d.valor(passo), passo != .ombreira {
            let l = Tema.nota("Registado: \(virgula(atual)) m"); l.textColor = Tema.verde; p.add(l)
        }
        if let aviso { let l = Tema.nota(aviso); l.textColor = .systemYellow; p.add(l) }

        if passo == .ombreira {
            p.botao(aVerificar ? "A verificar…" : "É aqui", cheio: true) { [weak self] in self?.marcarOmbreira() }
        } else {
            if laser.state != .ready {
                p.botao("Ligar o medidor", cheio: true) { [weak self] in
                    self?.laser.connect()
                    self?.showToast("A ligar ao medidor…")
                }
            } else {
                let l = Tema.nota("● Medidor ligado, à espera"); l.textColor = Tema.verde; p.add(l)
            }
            var atalhos = passo.atalhos
            if passo == .altura && d.categoria == "porta" { atalhos = ["2,00", "2,10"] }
            if !atalhos.isEmpty {
                p.grelha(atalhos, colunas: min(atalhos.count, atalhos.count > 3 ? 4 : 3)) { [weak self] op in
                    self?.draft?.bosch[passo] = nil
                    self?.draft?.escritos[passo] = Self.numero(op)
                    self?.avancar()
                }
            }
            p.botao("Escrever medida") { [weak self] in
                self?.pedirNumero(passo.nome, exemplo: "0,90", minimo: passo.limites.0, maximo: passo.limites.1) { v in
                    self?.draft?.bosch[passo] = nil
                    self?.draft?.escritos[passo] = v
                    self?.avancar()
                }
            }
            p.botao(d.valor(passo) == nil ? "Não consigo medir agora" : "Seguinte") { [weak self] in self?.avancar(saltar: true) }
        }
        var fundo: [(String, () -> Void)] = [("Cancelar", { [weak self] in self?.cancelarVao() })]
        if d.indice > 1 { fundo.insert(("‹ Passo anterior", { [weak self] in self?.recuar() }), at: 0) }
        p.add(linhaBotoes(fundo))
        showPanel(p)
    }

    static func numero(_ op: String) -> Double {
        if op == "Até ao chão" || op == "Junto ao canto" { return 0 }
        return Double(op.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    private func recuar() {
        guard let i = draft?.indice, i > 1 else { return }
        draft?.indice = i - 1
        showPasso()
    }

    private func marcarOmbreira() {
        guard !aVerificar, let d = draft, let frame = arView.session.currentFrame else { return }
        guard let ponto = currentDepthPoint() else { showPasso(aviso: "Sem profundidade nesse ponto (vidro?). Aponte à parede ou ao aro."); return }
        let cam = frame.camera.transform
        let timestamp = frame.timestamp
        let jpeg = jpegAtual(frame)
        let id = d.id
        confirmarNaParede(ponto, camara: cam,
                          repetir: { [weak self] in if self?.draft?.id == id { self?.showPasso() } },
                          aceitar: { [weak self] fora in
            guard let self, var d = self.draft, d.id == id, d.atual == .ombreira else { return }
            d.ponto = ponto
            d.pose = cam
            d.timestamp = timestamp
            d.jpeg = jpeg
            d.foraDaParede = fora
            d.larguraPosicao = Double(hypot(cam.columns.3.x - ponto[0], cam.columns.3.z - ponto[2]))
            self.addMarker(ponto, color: .systemGreen)
            self.haptic.notificationOccurred(.success)
            self.draft = d
            self.avancar()
        })
    }

    /// Avisa se o ponto apontado parece estar num objeto à frente da parede (ou para lá de um vidro).
    func confirmarNaParede(_ ponto: [Float], camara: simd_float4x4,
                           repetir: @escaping () -> Void, aceitar: @escaping (Bool) -> Void) {
        guard let handler else { aceitar(false); return }
        aVerificar = true
        let cam = SIMD3<Float>(camara.columns.3.x, camara.columns.3.y, camara.columns.3.z)
        let alvo = SIMD3<Float>(ponto[0], ponto[1], ponto[2])
        queue.async {
            let fora = VerificacaoPonto.foraDaParede(alvo, camara: cam, nuvem: handler.cloud.snapshotWorld())
            DispatchQueue.main.async {
                self.aVerificar = false
                guard self.draft != nil || self.elemento != nil else { return }
                guard fora else { aceitar(false); return }
                self.haptic.notificationOccurred(.warning)
                let p = PainelView()
                p.add(Tema.titulo("Este ponto não parece estar na parede"))
                p.add(Tema.nota("Pode ter apontado a um móvel ou a um ecrã, ou através de um vidro."))
                p.botao("Marcar outra vez", cheio: true) { repetir() }
                p.botao("Manter assim") { aceitar(true) }
                self.showPanel(p)
            }
        }
    }

    /// Segue para o passo seguinte, passando por cima do que já foi medido (exceto se o utilizador mandou seguir).
    func avancar(saltar: Bool = false) {
        draft?.indice += 1
        if !saltar {
            while let d = draft, let p = d.atual, d.valor(p) != nil { draft?.indice += 1 }
        }
        showPasso()
    }

    private func cancelarVao() {
        if let d = draft, let handler {
            let ids = d.medidas
            queue.async { for id in ids { handler.editMark(id) { m in m.tipo = "anulada"; m.vao = nil } } }
        }
        draft = nil
        bolasAtuais.forEach { arView.scene.removeAnchor($0) }
        bolasAtuais = []
        closePanel()
    }

    /// Como abre o vão.
    private func showFolha() {
        guard let d = draft else { return }
        let p = PainelView()
        p.add(indicadorPassos(1))
        if d.categoria == "porta" {
            p.add(Tema.titulo("Para onde abre a porta?"))
            p.botao("Para o meu lado", cheio: true) { [weak self] in self?.escolherAbertura("1 folha, abre para cá") }
            p.botao("Para o outro lado", cheio: true) { [weak self] in self?.escolherAbertura("1 folha, abre para lá") }
            p.botao("Outro tipo de porta…") { [weak self] in self?.showTiposPorta() }
        } else {
            let opcoes: [String]
            switch d.categoria {
            case "janela": opcoes = ["Correr", "Batente 1, para cá", "Batente 2, para cá", "Basculante", "Fixa"]
            case "portao": opcoes = ["De abrir", "De correr", "Seccionado"]
            default: opcoes = ["Portas de correr", "Portas de abrir"]
            }
            p.add(Tema.titulo(d.categoria == "janela" ? "Que janela é?" : "Como abre?"))
            p.add(Tema.nota("«Para cá» é para o lado onde está agora."))
            p.grelha(opcoes, colunas: 2) { [weak self] op in self?.escolherAbertura(op) }
        }
        p.botao("Não sei") { [weak self] in self?.escolherAbertura("Por definir") }
        p.botao("‹ Passo anterior") { [weak self] in
            guard let self, let n = self.draft?.passos.count else { return }
            self.draft?.indice = n - 1
            self.showPasso()
        }
        showPanel(p)
    }

    private func showTiposPorta() {
        let p = PainelView()
        p.add(Tema.titulo("Que porta é?"))
        p.add(Tema.nota("«Para cá» é para o lado onde está agora."))
        p.grelha(["2 folhas, para cá", "2 folhas, para lá", "Correr", "Sem porta"], colunas: 2) { [weak self] op in self?.escolherAbertura(op) }
        p.botao("Não sei") { [weak self] in self?.escolherAbertura("Por definir") }
        showPanel(p)
    }

    /// Portas e janelas de uma folha: perguntar sempre o lado do puxador.
    private func escolherAbertura(_ opcao: String) {
        guard let d = draft else { return }
        draft?.abertura = opcao
        let umaFolha = (d.categoria == "porta" && (opcao.hasPrefix("1 folha") || opcao == "Por definir"))
            || (d.categoria == "janela" && opcao.hasPrefix("Batente 1"))
        guard umaFolha else { guardarVao(puxador: nil); return }
        let p = PainelView()
        p.add(indicadorPassos(1))
        p.add(Tema.titulo("De que lado está o puxador?"))
        p.add(Tema.nota("Visto de onde está agora."))
        p.grelha(["◀ Esquerda", "Direita ▶"], colunas: 2) { [weak self] op in
            self?.guardarVao(puxador: op.contains("Esquerda") ? "esquerda" : "direita")
        }
        p.botao("Não sei") { [weak self] in self?.guardarVao(puxador: nil) }
        showPanel(p)
    }

    private func guardarVao(puxador: String?) {
        guard let d = draft, let handler else { return }
        draft = nil
        let opcao = d.abertura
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
                        poseColunas: colunas(d.pose), foto: "vao_\(d.id).jpg", anchorId: nil, timestamp: d.timestamp,
                        larguraBosch: d.bosch[.largura])
        v.larguraDigitada = d.escritos[.largura]
        v.larguraPosicao = d.larguraPosicao
        v.alturaDigitada = d.valor(.altura)
        v.peitoril = d.valor(.peitoril)
        v.distanciaEsquerda = d.valor(.distEsq)
        v.distanciaDireita = d.valor(.distDir)
        v.espessuraParede = d.valor(.espessura)
        v.ladoPontoMarcado = "esquerda"
        v.ladoPuxador = puxador
        if let puxador { v.dobradica = puxador == "esquerda" ? "direita" : "esquerda" }
        if d.foraDaParede { v.pontoForaDaParede = true }
        // o ponto marcado é a ombreira esquerda: é a das dobradiças se o puxador está à direita
        var an: [String: String] = ["pose": ancorarPose(d.pose)]
        if let id = ancorar(d.ponto) { an["ponto"] = id }
        if puxador == "direita" {
            v.dobradicaPonto = d.ponto
            if let id = ancorar(d.ponto) { an["dobradica"] = id }
        } else if puxador == "esquerda" {
            v.ombreiraPonto = d.ponto
            if let id = ancorar(d.ponto) { an["ombreira"] = id }
        }
        v.ancoras = an
        vaosFeitos.append(VaoResumo(id: d.id, categoria: d.categoria, largura: d.valor(.largura) ?? d.larguraPosicao ?? 0))
        let jpeg = d.jpeg
        queue.async { handler.addVao(v, jpeg: jpeg) }
        feitos.append(Feito(id: d.id, nome: "\(nomeCategoria(d.categoria)) \(d.id)", bolas: bolasAtuais))
        bolasAtuais = []
        closePanel()
        showToast("\(d.id) registado")
        if !medidasLivres.isEmpty { perguntarProxima() }
    }
}
