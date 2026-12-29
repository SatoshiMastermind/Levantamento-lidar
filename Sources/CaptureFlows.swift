import UIKit
import ARKit
import RealityKit
import CoreImage
import ImageIO
import simd

/// Elemento em marcação (pilar, quadro, viga…): um ou mais pontos.
struct ElementoDraft {
    let nome: String
    let total: Int               // 0 = os que forem precisos
    var pontos: [[Float]] = []
    var pose: simd_float4x4
    var timestamp: TimeInterval
    var jpeg: Data?
}

func virgula(_ v: Double, _ casas: Int = 3) -> String {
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

    func jpegAtual(_ frame: ARFrame) -> Data? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CIContext().jpegRepresentation(of: CIImage(cvPixelBuffer: frame.capturedImage), colorSpace: cs,
                                             options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8])
    }

    func colunas(_ t: simd_float4x4) -> [[Float]] {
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

    func showElemento(aviso: String? = nil) {
        guard let e = elemento else { return }
        let p = PainelView()
        let conta = e.total > 0 ? "ponto \(min(e.pontos.count + 1, e.total)) de \(e.total)" : "\(e.pontos.count) pontos"
        p.add(Tema.nota(conta))
        p.add(Tema.titulo(e.nome))
        p.add(Tema.nota(ajuda(e.nome)))
        if let aviso { let l = Tema.nota(aviso); l.textColor = .systemYellow; p.add(l) }
        p.botao("Marcar ponto", cheio: true) { [weak self] in
            guard let self, self.elemento != nil else { return }
            guard let q = self.currentDepthPoint(), let frame = self.arView.session.currentFrame else {
                self.showElemento(aviso: "Sem profundidade nesse ponto."); return
            }
            let aceitar: () -> Void = { [weak self] in
                guard let self, self.elemento != nil else { return }
                self.elemento?.pontos.append(q)
                self.addMarker(q, color: .systemTeal)
                self.haptic.notificationOccurred(.success)
                if let e = self.elemento, e.total > 0, e.pontos.count >= e.total { self.guardarElemento() } else { self.showElemento() }
            }
            if e.nome == "Quadro elétrico" || e.nome == "AC parede" {
                self.confirmarNaParede(q, camara: frame.camera.transform,
                                       repetir: { [weak self] in self?.showElemento() }, aceitar: { _ in aceitar() })
            } else { aceitar() }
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

    func guardarElemento() {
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

    // MARK: - Divisão, pé-direito e notas

    func divisaoTapped() {
        guard draft == nil, elemento == nil else { return }
        let p = PainelView()
        p.add(Tema.titulo("Em que divisão está?"))
        p.grelha(Self.nomesDivisao, colunas: 3) { [weak self] nome in self?.escolherDivisao(nome) }
        p.botao("Cancelar") { [weak self] in self?.closePanel() }
        showPanel(p)
    }

    static let nomesDivisao = ["Sala", "Cozinha", "Quarto", "WC", "Despensa", "Arrumos", "Hall", "Corredor", "Escritório", "Garagem", "Varanda", "Loja", "Armazém", "Sala de clientes", "Outra"]

    func escolherDivisao(_ nome: String) {
        guard nome == "Outra" else { entrarDivisao(nome); return }
        let a = UIAlertController(title: "Nome da divisão", message: nil, preferredStyle: .alert)
        a.addTextField { tf in tf.autocapitalizationType = .sentences }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { [weak self] _ in
            let t = (a.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { self?.entrarDivisao(t) }
        })
        present(a, animated: true)
    }

    func entrarDivisao(_ base: String) {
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
                self.pedirDivisao = false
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
            self.closePanel()
            self.armado = ("pe_direito", nil)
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
