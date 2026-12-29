import UIKit
import simd

/// Zonas por fechar: chão captado sem parede nem objeto ao lado. Trabalha sobre a cópia leve (10 cm),
/// numa grelha pequena e fora da fila de captura, para não pesar no iPhone.
enum ZonasPorFechar {
    struct Zona {
        let centro: SIMD3<Float>     // mundo, ~1 m acima do chão
        let tamanho: Int             // n.º de células de 10 cm
    }

    private struct Grelha {
        let w: Int, h: Int
        var a: [Bool]
        init(_ w: Int, _ h: Int) { self.w = w; self.h = h; a = [Bool](repeating: false, count: w * h) }
        func dilatar(_ r: Int) -> Grelha {
            var t = Grelha(w, h), o = Grelha(w, h)
            for y in 0..<h { for x in 0..<w where a[y * w + x] {
                for xx in max(0, x - r)...min(w - 1, x + r) { t.a[y * w + xx] = true } } }
            for y in 0..<h { for x in 0..<w where t.a[y * w + x] {
                for yy in max(0, y - r)...min(h - 1, y + r) { o.a[yy * w + x] = true } } }
            return o
        }
        func invertida() -> Grelha { var g = self; for i in 0..<a.count { g.a[i] = !a[i] }; return g }
        func erodir(_ r: Int) -> Grelha { invertida().dilatar(r).invertida() }

        /// Manchas ligadas (8 vizinhos).
        func manchas() -> [[Int]] {
            var visto = [Bool](repeating: false, count: a.count)
            var out: [[Int]] = []
            for s in 0..<a.count where a[s] && !visto[s] {
                var pilha = [s], comp: [Int] = []
                visto[s] = true
                while let c = pilha.popLast() {
                    comp.append(c)
                    let x = c % w, y = c / w
                    for dy in -1...1 { for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                        let n = ny * w + nx
                        if a[n] && !visto[n] { visto[n] = true; pilha.append(n) }
                    } }
                }
                out.append(comp)
            }
            return out
        }
    }

    static func detetar(_ pontos: [SIMD3<Float>]) -> [Zona] {
        guard pontos.count > 1500 else { return [] }
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for p in pontos { mn = simd_min(mn, p); mx = simd_max(mx, p) }
        // chão: moda das alturas na metade inferior (bins de 5 cm)
        let nb = max(1, Int((mx.y - mn.y) / 0.05) + 1)
        var hist = [Int](repeating: 0, count: nb)
        for p in pontos { hist[min(nb - 1, Int((p.y - mn.y) / 0.05))] += 1 }
        var melhor = 0
        for i in 0..<(nb / 2 + 1) where hist[i] > hist[melhor] { melhor = i }
        let chao = mn.y + (Float(melhor) + 0.5) * 0.05

        let cs: Float = 0.1
        let W = Int((mx.x - mn.x) / cs) + 9, H = Int((mx.z - mn.z) / cs) + 9
        guard W * H < 600_000 else { return [] }
        var piso = Grelha(W, H), solido = Grelha(W, H), tudo = Grelha(W, H)
        for p in pontos {
            let h = p.y - chao
            guard h < 2.2 else { continue }
            let i = (Int((p.z - mn.z) / cs) + 4) * W + Int((p.x - mn.x) / cs) + 4
            if abs(h) < 0.09 { piso.a[i] = true; tudo.a[i] = true }
            else if h > 0.15 { solido.a[i] = true; tudo.a[i] = true }
        }
        // interior = chão + objetos, fechado; só manchas > 0,5 m²; buracos preenchidos
        var dentro = Grelha(W, H)
        for m in tudo.dilatar(2).erodir(2).manchas() where m.count > 50 { for c in m { dentro.a[c] = true } }
        var fora = Grelha(W, H)
        var pilha: [Int] = []
        for x in 0..<W { pilha.append(x); pilha.append((H - 1) * W + x) }
        for y in 0..<H { pilha.append(y * W); pilha.append(y * W + W - 1) }
        while let c = pilha.popLast() {
            if fora.a[c] || dentro.a[c] { continue }
            fora.a[c] = true
            let x = c % W, y = c / W
            if x > 0 { pilha.append(c - 1) }; if x < W - 1 { pilha.append(c + 1) }
            if y > 0 { pilha.append(c - W) }; if y < H - 1 { pilha.append(c + W) }
        }
        let interior = fora.invertida()
        let miolo = interior.erodir(1)
        let junto = solido.dilatar(2)
        var frente = Grelha(W, H)
        for i in 0..<frente.a.count where interior.a[i] && !miolo.a[i] && !junto.a[i] { frente.a[i] = true }

        var zonas: [Zona] = []
        for m in frente.manchas() where m.count >= 6 {
            var sx: Float = 0, sz: Float = 0
            for c in m { sx += Float(c % W - 4); sz += Float(c / W - 4) }
            let n = Float(m.count)
            zonas.append(Zona(centro: SIMD3<Float>(mn.x + (sx / n + 0.5) * cs, chao + 1.0, mn.z + (sz / n + 0.5) * cs), tamanho: m.count))
        }
        return zonas.sorted { $0.tamanho > $1.tamanho }
    }

    /// «à sua esquerda, a 3 m» — relativo à direção para onde o telemóvel aponta.
    static func indicacao(_ zona: Zona, camara t: simd_float4x4) -> String {
        let d = SIMD2<Float>(zona.centro.x - t.columns.3.x, zona.centro.z - t.columns.3.z)
        var f = SIMD2<Float>(-t.columns.2.x, -t.columns.2.z)
        if simd_length(f) < 0.2 { f = SIMD2<Float>(t.columns.0.x, t.columns.0.z) }   // a olhar para o chão/teto
        f = simd_normalize(f)
        let frente = simd_dot(d, f), direita = d.x * -f.y + d.y * f.x
        let ang = atan2(direita, frente) * 180 / .pi
        let onde: String
        switch ang {
        case -40...40: onde = "↑ em frente"
        case 40..<140: onde = "→ à sua direita"
        case -140 ..< -40: onde = "← à sua esquerda"
        default: onde = "↓ atrás de si"
        }
        return "\(onde), a \(max(1, Int(simd_length(d).rounded()))) m"
    }
}

/// Mapa visto de cima, leve: células de 10 cm já captadas, percurso e posição atual.
/// «Para cima» é a direção para onde o telemóvel olhava ao começar.
enum MapaLeve {
    static func desenhar(celulas: Set<SIMD2<Int32>>, percurso: [SIMD2<Float>], camara: simd_float4x4?, zonas: [SIMD3<Float>] = [], lado: CGFloat) -> UIImage? {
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
            UIColor.systemRed.setStroke(); g.setLineWidth(max(3, lado / 90))
            for z in zonas {
                let p = ponto(z.x, z.z), r = lado / 16
                g.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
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
        info.text = "Branco = já captado · laranja = percurso · verde = início · azul = onde está · círculos vermelhos = falta captar."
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
