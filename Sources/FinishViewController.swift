import UIKit

/// Fim do levantamento: nome, o que falta para a planta sair à primeira e lista por tipo de espaço.
final class FinishViewController: UIViewController {
    var onClose: ((String, String, [String: Bool], Bool) -> Void)?
    var onTipo: ((String) -> Void)?
    var onCompletar: ((String) -> Void)?
    var notasGerais = ""
    private let listaStack = UIStackView()
    private let notasView = UITextView()

    private let nome: String
    private let resumo: String
    private let faltas: [String]
    private var tipo: String
    private var marcadas: [String: Bool]
    private let field = UITextField()

    init(nome: String, resumo: String, faltas: [String], tipo: String, marcadas: [String: Bool]) {
        self.nome = nome; self.resumo = resumo; self.faltas = faltas; self.tipo = tipo; self.marcadas = marcadas
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    static func lista(_ tipo: String) -> [String] {
        switch tipo {
        case "Restauração":
            return ["Água e esgotos", "Caixa de gordura", "Gás e contadores", "Exaustão e chaminé", "Quadro elétrico",
                    "Saídas e extintores", "Balcão e altura", "Degrau na entrada", "Teto falso: altura acima"]
        case "Comércio / escritório":
            return ["Quadro elétrico", "Contadores", "Ar condicionado", "Saídas e extintores", "Degrau na entrada", "Teto falso: altura acima", "WC"]
        default:
            return ["Quadro elétrico", "Contadores (água, gás, luz)", "Ar condicionado", "Chaminé e lareira"]
        }
    }

    nonisolated static func faltas(vaos: [VaoMark], marks: [LaserMark], divisoes: [Divisao]) -> [String] {
        var out: [String] = []
        for v in vaos where v.categoria != "outro" {
            if v.larguraBosch == nil && v.larguraDigitada == nil { out.append("\(v.id): falta a largura") }
            if v.categoria == "porta" && v.alturaDigitada == nil { out.append("\(v.id): altura da porta") }
        }
        if !marks.contains(where: { $0.tipo == "pe_direito" }) { out.append("Pé-direito sem medida Bosch") }
        let livres = marks.filter { $0.tipo == "livre" && $0.pontaA == nil }.count
        if livres > 0 { out.append("\(livres) medida(s) Bosch sem identificação") }
        if divisoes.isEmpty { out.append("Nenhuma divisão identificada") }
        return out
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Tema.fundo

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.addArrangedSubview(indicadorPassos(3))
        stack.addArrangedSubview(Tema.titulo(faltas.isEmpty ? "Está tudo!" : "Está quase!", size: 28))
        stack.addArrangedSubview(Tema.nota(resumo))

        field.text = nome
        field.attributedPlaceholder = NSAttributedString(string: "Dê um nome a este espaço", attributes: [.foregroundColor: Tema.texto2])
        field.textColor = .white
        field.backgroundColor = Tema.cartao
        field.layer.cornerRadius = 12
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.leftViewMode = .always
        field.returnKeyType = .done
        field.autocapitalizationType = .sentences
        field.addAction(UIAction { [weak self] _ in self?.field.resignFirstResponder() }, for: .editingDidEndOnExit)
        field.heightAnchor.constraint(equalToConstant: 50).isActive = true
        stack.addArrangedSubview(field)

        if faltas.isEmpty {
            stack.addArrangedSubview(marcaFeito("Larguras, alturas das portas e pé-direito"))
        }
        for f in faltas {
            let pode = f.hasSuffix("falta a largura") || f.hasSuffix("altura da porta") || f.hasPrefix("Pé-direito")
            let b = UIButton(type: .system)
            var c = UIButton.Configuration.filled()
            c.title = f
            if pode { c.subtitle = "Toque para completar" }
            c.image = UIImage(systemName: "exclamationmark.circle.fill")
            c.imagePadding = 10
            c.baseBackgroundColor = Tema.cartao
            c.baseForegroundColor = Tema.laranja
            c.cornerStyle = .large
            b.configuration = c
            b.contentHorizontalAlignment = .leading
            b.isUserInteractionEnabled = pode
            b.addAction(UIAction { [weak self] _ in self?.fechar(false, completar: f) }, for: .touchUpInside)
            stack.addArrangedSubview(b)
        }

        stack.addArrangedSubview(Tema.titulo("Que espaço é?", size: 17))
        let tipos = ["Habitação", "Restauração", "Comércio / escritório"]
        let seg = UISegmentedControl(items: ["Habitação", "Restauração", "Comércio"])
        seg.selectedSegmentIndex = tipos.firstIndex(of: tipo) ?? 0
        seg.overrideUserInterfaceStyle = .dark
        seg.addAction(UIAction { [weak self, weak seg] _ in
            guard let self, let i = seg?.selectedSegmentIndex, tipos.indices.contains(i) else { return }
            self.tipo = tipos[i]
            self.onTipo?(tipos[i])
            self.montarLista()
        }, for: .valueChanged)
        stack.addArrangedSubview(seg)

        stack.addArrangedSubview(Tema.titulo("Verificou? (toque: visto ou não há)", size: 17))
        listaStack.axis = .vertical
        listaStack.spacing = 14
        montarLista()
        stack.addArrangedSubview(listaStack)

        stack.addArrangedSubview(Tema.titulo("Notas gerais", size: 17))
        notasView.text = notasGerais
        notasView.font = .systemFont(ofSize: 16)
        notasView.textColor = .white
        notasView.backgroundColor = Tema.cartao
        notasView.layer.cornerRadius = 12
        notasView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        notasView.heightAnchor.constraint(equalToConstant: 110).isActive = true
        stack.addArrangedSubview(notasView)

        let concluir = UIButton(type: .system)
        concluir.configuration = Tema.botao("Gravar", cheio: true)
        concluir.addAction(UIAction { [weak self] _ in self?.fechar(true) }, for: .touchUpInside)
        let voltar = UIButton(type: .system)
        voltar.configuration = Tema.botao("Voltar", cheio: false)
        voltar.addAction(UIAction { [weak self] _ in self?.fechar(false) }, for: .touchUpInside)
        let botoes = UIStackView(arrangedSubviews: [concluir, voltar])
        botoes.axis = .vertical
        botoes.spacing = 8

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .onDrag
        [scroll, botoes].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: botoes.topAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            botoes.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            botoes.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            botoes.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])
    }

    private func marcaFeito(_ texto: String) -> UILabel {
        let l = Tema.nota("✓  " + texto)
        l.textColor = Tema.verde
        return l
    }

    private func montarLista() {
        listaStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in Self.lista(tipo) {
            let b = UIButton(type: .system)
            b.configuration = linha(item, marcadas[item] == true)
            b.contentHorizontalAlignment = .leading
            b.addAction(UIAction { [weak self, weak b] _ in
                guard let self else { return }
                let novo = !(self.marcadas[item] == true)
                self.marcadas[item] = novo
                b?.configuration = self.linha(item, novo)
            }, for: .touchUpInside)
            listaStack.addArrangedSubview(b)
        }
    }

    private func linha(_ item: String, _ on: Bool) -> UIButton.Configuration {
        var c = UIButton.Configuration.filled()
        c.title = item
        c.image = UIImage(systemName: on ? "checkmark.circle.fill" : "circle")
        c.imagePadding = 10
        c.baseBackgroundColor = Tema.cartao
        c.baseForegroundColor = on ? Tema.verde : .white
        c.cornerStyle = .large
        return c
    }

    private func fechar(_ concluir: Bool, completar: String? = nil) {
        let n = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let m = marcadas
        let done = onClose
        let texto = notasView.text ?? ""
        let seguir = onCompletar
        dismiss(animated: true) {
            done?(n, texto, m, concluir)
            if let completar { seguir?(completar) }
        }
    }
}
