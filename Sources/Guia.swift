import UIKit
import RealityKit

/// Percurso guiado: um passo de cada vez, sempre com uma saída.
enum Etapa: Int { case paredes = 0, portas, altura }

struct Feito {
    let id: String
    let nome: String
    let bolas: [AnchorEntity]
}

/// Indicador «Paredes · Portas e janelas · Altura · Terminar».
func indicadorPassos(_ atual: Int) -> UIStackView {
    let nomes = ["Paredes", "Portas e janelas", "Altura", "Terminar"]
    let linha = UIStackView()
    linha.distribution = .fillEqually
    linha.alignment = .top
    linha.spacing = 6
    for (i, n) in nomes.enumerated() {
        let barra = UIView()
        barra.backgroundColor = i <= atual ? Tema.laranja : Tema.cartao
        barra.layer.cornerRadius = 2
        barra.heightAnchor.constraint(equalToConstant: 4).isActive = true
        let l = UILabel()
        l.text = n
        l.numberOfLines = 2
        l.font = .systemFont(ofSize: 11, weight: i == atual ? .bold : .regular)
        l.textColor = i == atual ? .white : Tema.texto2
        let coluna = UIStackView(arrangedSubviews: [barra, l])
        coluna.axis = .vertical
        coluna.spacing = 4
        linha.addArrangedSubview(coluna)
    }
    return linha
}

extension PointCloudViewController {

    /// Cartão do passo atual, no fundo do ecrã.
    func mostrarGuia() {
        bottomBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let p = PainelView()
        p.add(indicadorPassos(etapa.rawValue))
        if etapa == .altura { armado = (tipo: "pe_direito", vao: nil) } else { armado = nil }

        switch etapa {
        case .paredes:
            p.add(Tema.titulo("Ande devagar à volta da divisão"))
            p.add(Tema.nota("Aponte às paredes. A app avisa se faltar alguma."))
            if zonasAbertas > 0 {
                let l = Tema.nota("Falta ver \(zonasAbertas) zona\(zonasAbertas == 1 ? "" : "s") (veja o mapa)")
                l.textColor = Tema.laranja
                p.add(l)
            }
            p.botao("Já dei a volta", cheio: true) { [weak self] in self?.irPara(.portas) }

        case .portas:
            p.add(Tema.titulo("O que há nesta divisão?"))
            p.grelha(["Porta", "Janela", "Quadro elétrico", "Pilar"], colunas: 2) { [weak self] t in
                switch t {
                case "Porta": self?.startVao("porta")
                case "Janela": self?.startVao("janela")
                default: self?.startElemento(t)
                }
            }
            var outros: [(String, () -> Void)] = [("Mais coisas…", { [weak self] in self?.marcarTapped() })]
            if !feitos.isEmpty { outros.append(("↶ Desfazer", { [weak self] in self?.desfazer() })) }
            p.add(linhaBotoes(outros))
            p.botao("Já está tudo  →", cheio: true) { [weak self] in self?.irPara(.altura) }

        case .altura:
            p.add(Tema.titulo("Do chão ao teto"))
            if let m = peMedidas.last(where: { $0.divisao == divisaoNome }) {
                let l = Tema.titulo(String(format: "%.3f m", m.metros).replacingOccurrences(of: ".", with: ","), size: 34)
                l.textColor = Tema.verde
                p.add(l)
            } else {
                p.add(Tema.nota("Pouse o medidor no chão, virado para cima, e carregue no botão dele."))
            }
            if laser.state != .ready {
                p.botao("Ligar o medidor") { [weak self] in
                    self?.laser.connect()
                    self?.showToast("A ligar ao medidor…")
                }
            }
            p.botao("Terminar", cheio: true) { [weak self] in self?.finishTapped() }
            p.add(linhaBotoes([("Há outra divisão", { [weak self] in
                self?.irPara(.paredes)
                self?.divisaoTapped()
            }), ("Voltar atrás", { [weak self] in self?.irPara(.portas) })]))
        }
        bottomBar.addArrangedSubview(p)
    }

    private func linhaBotoes(_ botoes: [(String, () -> Void)]) -> UIStackView {
        let linha = UIStackView()
        linha.spacing = 8
        linha.distribution = .fillEqually
        for (titulo, acao) in botoes {
            let b = UIButton(type: .system)
            b.configuration = Tema.botao(titulo, cheio: false)
            b.addAction(UIAction { _ in acao() }, for: .touchUpInside)
            linha.addArrangedSubview(b)
        }
        return linha
    }

    func irPara(_ e: Etapa) {
        etapa = e
        mostrarGuia()
    }

    /// Apaga o último elemento marcado (e as medidas que lhe pertencem).
    func desfazer() {
        guard let ultimo = feitos.last, let handler else { return }
        let a = UIAlertController(title: "Apagar \(ultimo.nome)?", message: nil, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Não", style: .cancel))
        a.addAction(UIAlertAction(title: "Apagar", style: .destructive) { [weak self] _ in
            guard let self, !self.feitos.isEmpty else { return }
            self.feitos.removeLast()
            ultimo.bolas.forEach { self.arView.scene.removeAnchor($0) }
            self.vaosFeitos.removeAll { $0.id == ultimo.id }
            self.queue.async { handler.removeVao(ultimo.id) }
            self.mostrarGuia()
        })
        present(a, animated: true)
    }

    /// A partir do ecrã final: completar logo uma medida em falta.
    func completar(_ falta: String) {
        let id = String(falta.split(separator: ":").first ?? "")
        if falta.hasSuffix("falta a largura") {
            let p = PainelView()
            p.add(Tema.titulo("Meça a largura de \(id)"))
            p.add(Tema.nota("Encoste o fundo do medidor a um lado e carregue no botão dele."))
            if laser.state != .ready {
                p.botao("Ligar o medidor", cheio: true) { [weak self] in self?.laser.connect() }
            }
            p.botao("Escrever medida") { [weak self] in
                self?.pedirNumero("Largura de \(id)", exemplo: "0,90", minimo: 0.2, maximo: 15) { v in
                    guard let self, let handler = self.handler else { return }
                    self.queue.async { handler.setLargura(id, v) }
                    self.closePanel()
                    self.finishTapped()
                }
            }
            p.botao("Cancelar") { [weak self] in self?.closePanel() }
            showPanel(p)
            armado = ("largura_vao", id)
        } else if falta.hasSuffix("altura da porta") {
            let p = PainelView()
            p.add(Tema.titulo("Altura de \(id)"))
            p.grelha(["2,00", "2,10", "Outra"], colunas: 3) { [weak self] op in
                let guardar: (Double) -> Void = { v in
                    guard let self, let handler = self.handler else { return }
                    self.queue.async { handler.setAltura(id, v) }
                    self.closePanel()
                    self.finishTapped()
                }
                if op == "Outra" { self?.pedirNumero("Altura de \(id)", exemplo: "2,05", minimo: 0.5, maximo: 5, guardar) }
                else if let v = Double(op.replacingOccurrences(of: ",", with: ".")) { guardar(v) }
            }
            p.botao("Cancelar") { [weak self] in self?.closePanel() }
            showPanel(p)
        } else if falta.hasPrefix("Pé-direito") {
            irPara(.altura)
        }
    }

    func pedirNumero(_ titulo: String, exemplo: String, minimo: Double, maximo: Double, _ guardar: @escaping (Double) -> Void) {
        let a = UIAlertController(title: titulo, message: "Em metros, por exemplo \(exemplo).", preferredStyle: .alert)
        a.addTextField { tf in tf.keyboardType = .decimalPad }
        a.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        a.addAction(UIAlertAction(title: "Guardar", style: .default) { [weak self] _ in
            let t = (a.textFields?.first?.text ?? "").replacingOccurrences(of: ",", with: ".")
            guard let v = Double(t), v > minimo, v < maximo else { self?.showToast("Medida inválida"); return }
            guardar(v)
        })
        present(a, animated: true)
    }
}
