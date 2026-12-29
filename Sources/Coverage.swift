import UIKit
import simd

/// Mapa visto de cima, leve: células de 10 cm já captadas, percurso e posição atual.
/// «Para cima» é a direção para onde o telemóvel olhava ao começar.
enum MapaLeve {
    static func desenhar(celulas: Set<SIMD2<Int32>>, percurso: [SIMD2<Float>], camara: simd_float4x4?, lado: CGFloat) -> UIImage? {
        guard celulas.count > 20 else { return nil }
        var mn = SIMD2<Int32>(Int32.max, Int32.max), mx = SIMD2<Int32>(Int32.min, Int32.min)
        for c in celulas {
            mn = SIMD2<Int32>(min(mn.x, c.x), min(mn.y, c.y)); mx = SIMD2<Int32>(max(mx.x, c.x), max(mx.y, c.y))
        }
        let n = CGFloat(max(mx.x - mn.x, mx.y - mn.y) + 10)
        let px = lado / max(n, 40)
        func ponto(_ x: Float, _ z: Float) -> CGPoint {
            CGPoint(x: (CGFloat(x / 0.1) - CGFloat(mn.x) + 5) * px, y: (CGFloat(z / 0.1) - CGFloat(mn.y) + 5) * px)
        }
        let formato = UIGraphicsImageRendererFormat(); formato.scale = 1; formato.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: lado, height: lado), format: formato).image { ctx in
            let g = ctx.cgContext
            UIColor(white: 0.12, alpha: 1).setFill(); g.fill(CGRect(x: 0, y: 0, width: lado, height: lado))
            UIColor.white.setFill()
            let t = max(1.5, px)
            for c in celulas {
                g.fill(CGRect(x: (CGFloat(c.x - mn.x) + 5) * px, y: (CGFloat(c.y - mn.y) + 5) * px, width: t, height: t))
            }
            if let primeiro = percurso.first {
                UIColor.systemOrange.setStroke(); g.setLineWidth(max(1.5, lado / 250))
                g.move(to: ponto(primeiro.x, primeiro.y))
                for p in percurso.dropFirst() { g.addLine(to: ponto(p.x, p.y)) }
                g.strokePath()
                let i = ponto(primeiro.x, primeiro.y), r = lado / 60
                UIColor.systemGreen.setFill(); g.fillEllipse(in: CGRect(x: i.x - r, y: i.y - r, width: 2 * r, height: 2 * r))
            }
            if let T = camara {
                let c = ponto(T.columns.3.x, T.columns.3.z), r = lado / 45
                UIColor.systemBlue.setFill(); g.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            }
        }
    }
}

/// Mapa em grande, com zoom.
final class MapaViewController: UIViewController, UIScrollViewDelegate {
    private let imagem: UIImageView
    init(imagem: UIImage) { self.imagem = UIImageView(image: imagem); super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        let scroll = UIScrollView(); scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 5; scroll.delegate = self
        imagem.contentMode = .scaleAspectFit
        let info = UILabel(); info.numberOfLines = 0; info.textColor = .white; info.font = .systemFont(ofSize: 15)
        info.text = "Branco = já captado · laranja = percurso · verde = início · azul = onde está."
        let fechar = UIButton(type: .system)
        var c = UIButton.Configuration.filled(); c.title = "Voltar ao levantamento"; c.cornerStyle = .capsule
        fechar.configuration = c
        fechar.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        [scroll, info, fechar, imagem].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        [scroll, info, fechar].forEach { view.addSubview($0) }
        scroll.addSubview(imagem)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: info.topAnchor, constant: -8),
            imagem.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imagem.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imagem.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imagem.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            imagem.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imagem.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            info.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            info.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            info.bottomAnchor.constraint(equalTo: fechar.topAnchor, constant: -12),
            fechar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            fechar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imagem }
}
