import UIKit

/// Cores e estilos da captura (fundo escuro, ações a laranja).
enum Tema {
    static let fundo = UIColor(red: 14 / 255, green: 16 / 255, blue: 19 / 255, alpha: 1)
    static let cartao = UIColor(red: 28 / 255, green: 32 / 255, blue: 38 / 255, alpha: 1)
    static let laranja = UIColor(red: 245 / 255, green: 165 / 255, blue: 36 / 255, alpha: 1)
    static let verde = UIColor(red: 125 / 255, green: 219 / 255, blue: 168 / 255, alpha: 1)
    static let texto2 = UIColor(white: 0.68, alpha: 1)

    static func botao(_ title: String, cheio: Bool) -> UIButton.Configuration {
        var c = UIButton.Configuration.filled()
        c.title = title
        c.cornerStyle = .capsule
        c.buttonSize = .large
        c.baseBackgroundColor = cheio ? laranja : cartao
        c.baseForegroundColor = cheio ? .black : .white
        c.titleAlignment = .center
        return c
    }

    static func chip(_ title: String) -> UIButton.Configuration {
        var c = UIButton.Configuration.filled()
        c.title = title
        c.cornerStyle = .capsule
        c.baseBackgroundColor = fundo.withAlphaComponent(0.85)
        c.baseForegroundColor = .white
        return c
    }

    static func grande(_ title: String, icon: String, cheio: Bool) -> UIButton.Configuration {
        var c = botao(title, cheio: cheio)
        c.cornerStyle = .large
        c.image = UIImage(systemName: icon)
        c.imagePlacement = .top
        c.imagePadding = 6
        return c
    }

    static func titulo(_ t: String, size: CGFloat = 22) -> UILabel {
        let l = UILabel()
        l.text = t
        l.font = .boldSystemFont(ofSize: size)
        l.textColor = .white
        l.numberOfLines = 0
        return l
    }

    static func nota(_ t: String) -> UILabel {
        let l = UILabel()
        l.text = t
        l.font = .systemFont(ofSize: 14)
        l.textColor = texto2
        l.numberOfLines = 0
        return l
    }
}

final class PaddedLabel: UILabel {
    private let inset = UIEdgeInsets(top: 7, left: 11, bottom: 7, right: 11)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: inset)) }
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + inset.left + inset.right, height: s.height + inset.top + inset.bottom)
    }
    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines n: Int) -> CGRect {
        let r = super.textRect(forBounds: bounds.inset(by: inset), limitedToNumberOfLines: n)
        return r.inset(by: UIEdgeInsets(top: -inset.top, left: -inset.left, bottom: -inset.bottom, right: -inset.right))
    }
}

/// Painel inferior: não tapa a mira nem pára a câmara. O conteúdo tem scroll se não couber.
final class PainelView: UIView {
    let stack = UIStackView()
    private let scroll = UIScrollView()

    init() {
        super.init(frame: .zero)
        backgroundColor = Tema.fundo.withAlphaComponent(0.95)
        layer.cornerRadius = 26
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        stack.axis = .vertical
        stack.spacing = 12
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.addSubview(stack)
        let fit = scroll.heightAnchor.constraint(equalTo: stack.heightAnchor)
        fit.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            scroll.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            fit
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    @discardableResult
    func add(_ v: UIView) -> PainelView { stack.addArrangedSubview(v); return self }

    /// Botão de largura inteira.
    @discardableResult
    func botao(_ title: String, cheio: Bool = false, _ action: @escaping () -> Void) -> PainelView {
        let b = UIButton(type: .system)
        b.configuration = Tema.botao(title, cheio: cheio)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return add(b)
    }

    /// Grelha de botões (2 ou 3 colunas).
    @discardableResult
    func grelha(_ titles: [String], colunas: Int, _ action: @escaping (String) -> Void) -> PainelView {
        var i = 0
        while i < titles.count {
            let row = UIStackView()
            row.spacing = 8
            row.distribution = .fillEqually
            for k in 0..<colunas {
                if i + k < titles.count {
                    let t = titles[i + k]
                    let b = UIButton(type: .system)
                    var c = Tema.botao(t, cheio: false)
                    c.cornerStyle = .large
                    c.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 4, bottom: 14, trailing: 4)
                    b.configuration = c
                    b.addAction(UIAction { _ in action(t) }, for: .touchUpInside)
                    row.addArrangedSubview(b)
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            add(row)
            i += colunas
        }
        return self
    }
}
