import UIKit
import ARKit
import RealityKit
import CoreImage
import ImageIO
import simd

/// Vão em marcação: um ponto na ombreira, a largura (Bosch) e, nas portas, a altura.
struct VaoDraft {
    enum Passo { case ombreira, largura, altura }
    let id: String
    let categoria: String        // porta, janela, portao, roupeiro
    var passos: [Passo]
    var indice = 0
    var ponto: [Float]?
    var pose: simd_float4x4
    var timestamp: TimeInterval
    var jpeg: Data?
    var larguraBosch: Double?
    var larguraDigitada: Double?
    var larguraPosicao: Double?  // estimativa: distância do iPhone ao ponto marcado
    var altura: Double?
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
        mostrarGuia()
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
        p.add(Tema.titulo("Mais coisas"))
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
        p.add(Tema.nota("Outros"))
        p.botao("Nota com fotografia") { [weak self] in self?.closePanel(); self?.notaTapped() }
        p.botao(paused ? "Continuar a captar" : "Pausar a captura") { [weak self] in self?.pauseTapped(); self?.closePanel() }
        p.botao("Voltar") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    // MARK: - Vãos (um ponto e a largura)

    func startVao(_ categoria: String) {
        guard let frame = arView.session.currentFrame else { return }
        var passos: [VaoDraft.Passo] = [.ombreira, .largura]
        if categoria == "porta" { passos.append(.altura) }
        armado = nil
        bolasAtuais = []
        draft = VaoDraft(id: "V\(vaoCount + 1)", categoria: categoria, passos: passos,
                         ponto: nil, pose: frame.camera.transform,
                         timestamp: frame.timestamp, jpeg: jpegAtual(frame))
        showPasso()
    }

    private func textoPasso(_ passo: VaoDraft.Passo, _ cat: String) -> (String, String) {
        switch passo {
        case .ombreira:
            if cat == "porta" { return ("Aponte ao lado onde a porta está presa", "É o lado das dobradiças.") }
            return ("Aponte a um dos lados", "Ao aro, não ao vidro.")
        case .largura:
            return ("Meça a largura", "Encoste o fundo do medidor a um lado e carregue no botão dele.")
        case .altura:
            return ("Altura da porta", "Toque na altura.")
        }
    }

    func showPasso(aviso: String? = nil) {
        guard let d = draft else { return }
        guard d.indice < d.passos.count else { showFolha(); return }
        let passo = d.passos[d.indice]
        let (t, texto) = textoPasso(passo, d.categoria)
        let p = PainelView()
        p.add(indicadorPassos(1))
        p.add(Tema.nota("\(d.id) · \(d.categoria == "portao" ? "portão" : d.categoria)"))
        p.add(Tema.titulo(t))
        p.add(Tema.nota(texto))
        if let l = d.larguraBosch, passo == .ombreira { p.add(Tema.nota("Largura Bosch já registada: \(virgula(l)) m")) }
        if let aviso { let l = Tema.nota(aviso); l.textColor = .systemYellow; p.add(l) }
        switch passo {
        case .ombreira:
            p.botao("É aqui", cheio: true) { [weak self] in self?.marcarOmbreira() }
        case .largura:
            if laser.state != .ready {
                p.botao("Ligar o medidor", cheio: true) { [weak self] in
                    self?.laser.connect()
                    self?.showToast("A ligar ao medidor…")
                }
            } else {
                let l = Tema.nota("● Medidor ligado, à espera"); l.textColor = Tema.verde; p.add(l)
            }
            p.botao("Escrever medida") { [weak self] in self?.pedirLargura() }
        case .altura:
            p.grelha(["2,00", "2,10", "Outra", "Não sei"], colunas: 2) { [weak self] op in
                if op == "Outra" { self?.pedirAltura() }
                else {
                    self?.draft?.altura = Double(op.replacingOccurrences(of: ",", with: "."))
                    self?.avancar()
                }
            }
        }
        p.botao("Cancelar") { [weak self] in self?.cancelarVao() }
        showPanel(p)
    }

    private func marcarOmbreira() {
        guard var d = draft, let frame = arView.session.currentFrame else { return }
        guard let ponto = currentDepthPoint() else { showPasso(aviso: "Sem profundidade nesse ponto (vidro?). Aponte à parede ou ao aro."); return }
        let cam = frame.camera.transform
        d.ponto = ponto
        d.pose = cam
        d.timestamp = frame.timestamp
        d.jpeg = jpegAtual(frame)
        d.larguraPosicao = Double(hypot(cam.columns.3.x - ponto[0], cam.columns.3.z - ponto[2]))
        addMarker(ponto, color: .systemGreen)
        haptic.notificationOccurred(.success)
        draft = d
        avancar()
    }

    /// Alternativa ao Bosch: medida tirada à fita e escrita à mão.
    private func pedirLargura() {
        let a = UIAlertController(title: "Largura", message: "Em metros, por exemplo 0,90.", preferredStyle: .alert)
        a.addTextField { tf in tf.keyboardType = .decimalPad }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { [weak self] _ in
            guard let self else { return }
            let t = (a.textFields?.first?.text ?? "").replacingOccurrences(of: ",", with: ".")
            guard let v = Double(t), v > 0.2, v < 15 else { self.showPasso(aviso: "Medida inválida."); return }
            self.draft?.larguraDigitada = v
            self.avancar()
        })
        present(a, animated: true)
    }

    private func pedirAltura() {
        let a = UIAlertController(title: "Altura da porta", message: "Em metros, por exemplo 2,05.", preferredStyle: .alert)
        a.addTextField { tf in tf.keyboardType = .decimalPad }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { [weak self] _ in
            guard let self else { return }
            let t = (a.textFields?.first?.text ?? "").replacingOccurrences(of: ",", with: ".")
            guard let v = Double(t), v > 0.5, v < 5 else { self.showPasso(aviso: "Altura inválida."); return }
            self.draft?.altura = v
            self.avancar()
        })
        present(a, animated: true)
    }

    private func avancar() {
        draft?.indice += 1
        // a largura já foi medida antes de marcar a ombreira: não voltar a pedir
        if let d = draft, d.indice < d.passos.count, d.passos[d.indice] == .largura, d.larguraBosch != nil { draft?.indice += 1 }
        showPasso()
    }

    private func cancelarVao() {
        if let d = draft, let handler {
            let ids = d.medidas
            queue.async { for id in ids { handler.editMark(id) { m in m.tipo = "livre"; m.vao = nil } } }
        }
        draft = nil
        bolasAtuais.forEach { arView.scene.removeAnchor($0) }
        bolasAtuais = []
        closePanel()
    }

    /// Último passo: só um toque sobre a folha.
    private func showFolha() {
        guard let d = draft else { return }
        if d.categoria == "porta" {
            let p = PainelView()
            p.add(indicadorPassos(1))
            p.add(Tema.titulo("Para onde abre a porta?"))
            p.botao("Para o meu lado", cheio: true) { [weak self] in self?.guardarVao("1 folha, abre para cá") }
            p.botao("Para o outro lado", cheio: true) { [weak self] in self?.guardarVao("1 folha, abre para lá") }
            p.botao("Outro tipo de porta…") { [weak self] in self?.showTiposPorta() }
            p.botao("Não sei") { [weak self] in self?.guardarVao("Por definir") }
            showPanel(p)
            return
        }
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
        p.botao("Não sei") { [weak self] in self?.guardarVao("Por definir") }
        showPanel(p)
    }

    private func showTiposPorta() {
        let p = PainelView()
        p.add(Tema.titulo("Que porta é?"))
        p.add(Tema.nota("«Para cá» é para o lado onde está agora."))
        p.grelha(["2 folhas, para cá", "2 folhas, para lá", "Correr", "Sem porta"], colunas: 2) { [weak self] op in self?.guardarVao(op) }
        p.botao("Não sei") { [weak self] in self?.guardarVao("Por definir") }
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
        v.dobradicaPonto = d.ponto
        v.larguraPosicao = d.larguraPosicao
        v.alturaDigitada = d.altura
        v.larguraDigitada = d.larguraDigitada
        var an: [String: String] = ["pose": ancorarPose(d.pose)]
        if let id = ancorar(d.ponto) { an["ponto"] = id }
        if let id = ancorar(d.ponto) { an["dobradica"] = id }
        v.ancoras = an
        vaosFeitos.append(VaoResumo(id: d.id, categoria: d.categoria, largura: d.larguraBosch ?? d.larguraDigitada ?? d.larguraPosicao ?? 0))
        let jpeg = d.jpeg
        queue.async { handler.addVao(v, jpeg: jpeg) }
        let nomeCat = d.categoria == "portao" ? "portão" : d.categoria
        feitos.append(Feito(id: d.id, nome: "\(nomeCat) \(d.id)", bolas: bolasAtuais))
        bolasAtuais = []
        closePanel()
        showToast("\(d.id) registado")
    }

    // MARK: - Elementos

    func startElemento(_ nome: String) {
        guard let frame = arView.session.currentFrame else { return }
        let pontos: [String: Int] = ["Pilar": 3, "Armário": 3, "Balcão": 3, "Vão de escada": 3, "Claraboia": 3, "Parede curva": 0, "Outro": 0,
                                     "AC teto": 1, "AC parede": 1, "Quadro elétrico": 1, "Loiças WC": 1]
        armado = nil
        bolasAtuais = []
        elemento = ElementoDraft(nome: nome, total: pontos[nome] ?? 2, pose: frame.camera.transform,
                                 timestamp: frame.timestamp, jpeg: jpegAtual(frame))
        showElemento()
    }

    private func ajuda(_ nome: String) -> String {
        switch nome {
        case "Pilar": return "Retangular: três cantos à vista. Redondo: três pontos à volta."
        case "Quadro elétrico", "AC parede": return "Um ponto no canto inferior esquerdo. A altura ao chão é calculada; o Bosch não é preciso."
        case "Armário", "Balcão": return "Três cantos: os dois da frente e um do fundo ou do topo."
        case "AC teto": return "Aponte ao chão, por baixo do aparelho. A altura é o pé-direito."
        case "Loiças WC": return "Um ponto sobre a peça."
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
        p.botao("Cancelar") { [weak self] in
            guard let self else { return }
            self.elemento = nil
            self.bolasAtuais.forEach { self.arView.scene.removeAnchor($0) }
            self.bolasAtuais = []
            self.closePanel()
        }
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
        feitos.append(Feito(id: id, nome: "\(e.nome) \(id)", bolas: bolasAtuais))
        bolasAtuais = []
        closePanel()
        showToast("\(id): \(e.nome) registado")
        if e.nome == "Quadro elétrico" || e.nome == "AC parede" { pedirDimensoes(id, e.nome) }
    }

    /// Opcional: tamanho escrito à mão (não depende do Bosch).
    private func pedirDimensoes(_ id: String, _ nome: String) {
        let a = UIAlertController(title: "\(nome): tamanho", message: "Opcional, em centímetros.", preferredStyle: .alert)
        a.addTextField { tf in tf.placeholder = "Largura"; tf.keyboardType = .numberPad }
        a.addTextField { tf in tf.placeholder = "Altura"; tf.keyboardType = .numberPad }
        a.addAction(UIAlertAction(title: "Sem medidas", style: .cancel))
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { [weak self] _ in
            guard let self, let handler = self.handler else { return }
            let l = a.textFields?.first?.text ?? "", h = a.textFields?.last?.text ?? ""
            guard !l.isEmpty || !h.isEmpty else { return }
            self.queue.async { handler.setDimensoes(id, "\(l) x \(h) cm") }
        })
        present(a, animated: true)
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
        var completou = false
        if let a = armado {
            tipo = a.tipo; vao = a.vao; armado = nil
            completou = a.tipo == "largura_vao"
        } else if let d = draft {
            vao = d.id
            let passo: VaoDraft.Passo? = d.indice < d.passos.count ? d.passos[d.indice] : nil
            let largura = passo == .ombreira || passo == .largura || (passo == nil && d.larguraBosch == nil) || (passo == .altura && m < 1.6)
            tipo = largura ? "largura_vao" : "altura_vao"
            if largura { draft?.larguraBosch = m } else { draft?.altura = m }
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
        if perguntar { perguntarMedida(id, m) }
        // medida recebida no passo que a pedia: segue sozinho
        if let d = draft, vao == d.id, d.indice < d.passos.count {
            let passo = d.passos[d.indice]
            if (passo == .largura && tipo == "largura_vao") || (passo == .altura && tipo == "altura_vao") { avancar() }
            else { showPasso() }
        }
        if completou {
            closePanel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.draft == nil, self.elemento == nil, self.panel == nil, self.presentedViewController == nil else { return }
                self.finishTapped()
            }
            voltarFim = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
        }
        else if tipo == "pe_direito" && panel == nil { mostrarGuia() }
        mostrarMedida(id, m, tipo: tipo, vao: vao)
    }

    // MARK: - Valor recebido do medidor

    /// Mostra em grande, durante 3 s, o valor que chegou, para se detetar logo uma leitura errada.
    private func mostrarMedida(_ id: String, _ m: Double, tipo: String, vao: String?) {
        boschCardWork?.cancel()
        boschCard?.removeFromSuperview()

        var destino = id
        if tipo == "largura_vao", let vao { destino = "\(id) · largura de \(vao)" }
        if tipo == "altura_vao", let vao { destino = "\(id) · altura de \(vao)" }
        if tipo == "pe_direito" { destino = "\(id) · pé-direito" }

        let valor = Tema.titulo("\(virgula(m)) m", size: 44)
        valor.textAlignment = .center
        let nota = Tema.nota(destino)
        nota.textAlignment = .center
        let anular = UIButton(type: .system)
        anular.configuration = Tema.botao("Medir outra vez", cheio: false)

        let card = UIStackView(arrangedSubviews: [valor, nota, anular])
        card.axis = .vertical
        card.spacing = 6
        card.isLayoutMarginsRelativeArrangement = true
        card.layoutMargins = UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        let fundo = UIView()
        fundo.backgroundColor = Tema.fundo.withAlphaComponent(0.95)
        fundo.layer.cornerRadius = 22
        fundo.layer.borderWidth = 2
        fundo.layer.borderColor = Tema.laranja.cgColor
        fundo.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        fundo.addSubview(card)
        view.addSubview(fundo)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: fundo.topAnchor),
            card.bottomAnchor.constraint(equalTo: fundo.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: fundo.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: fundo.trailingAnchor),
            fundo.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            fundo.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 130),
            fundo.widthAnchor.constraint(greaterThanOrEqualToConstant: 230)
        ])
        boschCard = fundo

        anular.addAction(UIAction { [weak self] _ in self?.anularMedida(id, m, tipo: tipo, vao: vao) }, for: .touchUpInside)
        haptic.notificationOccurred(.success)
        let work = DispatchWorkItem { [weak fundo] in fundo?.removeFromSuperview() }
        boschCardWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func anularMedida(_ id: String, _ m: Double, tipo: String, vao: String?) {
        guard let handler else { return }
        boschCardWork?.cancel()
        boschCard?.removeFromSuperview()
        voltarFim?.cancel()
        medidasLivres.remove(id)
        queue.async { handler.anularMedida(id, metros: m, vao: vao) }
        if tipo == "pe_direito", let i = peMedidas.lastIndex(where: { $0.metros == m }) {
            peMedidas.remove(at: i)
            if peMedidas.isEmpty { peButton.configuration = Tema.chip("Pé-direito  ›") } else { refreshPe() }
        }
        if let d = draft, d.id == vao {
            // voltar ao passo que pedia esta medida
            let passo: VaoDraft.Passo = tipo == "altura_vao" ? .altura : .largura
            if tipo == "altura_vao" { draft?.altura = nil } else { draft?.larguraBosch = nil }
            if let i = d.passos.firstIndex(of: passo), d.indice > i { draft?.indice = i }
            showPasso()
        } else if tipo == "largura_vao", let vao, draft == nil {
            completar("\(vao): falta a largura")
        } else if draft == nil && elemento == nil {
            closePanel()
        }
        showToast("\(id) anulada: volte a medir")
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
                if self.panel == nil { self.mostrarGuia() }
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
