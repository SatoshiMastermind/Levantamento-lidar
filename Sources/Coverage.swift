import UIKit
import simd

extension AnchoredCloud {
    /// Amostra dos pontos já gravados em coordenadas do mundo (chamar na fila de processamento).
    func snapshotWorld(maxPoints: Int = 600_000) -> [SIMD3<Float>] {
        let total = keyframes.reduce(0) { $0 + $1.voxels.count }
        guard total > 0 else { return [] }
        let step = max(1, total / maxPoints)
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(total / step + 1)
        var i = 0
        for kf in keyframes {
            let T = kf.initial
            for (_, v) in kf.voxels {
                i += 1
                if i % step != 0 { continue }
                let n = Float(v.n)
                let w = T * SIMD4<Float>(v.sx / n, v.sy / n, v.sz / n, 1)
                out.append(SIMD3<Float>(w.x, w.y, w.z))
            }
        }
        return out
    }
}

/// Mapa de cobertura visto de cima: o que já foi captado e onde há limites por fechar.
enum CoverageMap {
    struct Result { let image: UIImage; let openZones: Int }

    private struct Grid {
        let w: Int, h: Int
        var a: [UInt8]
        init(_ w: Int, _ h: Int) { self.w = w; self.h = h; a = [UInt8](repeating: 0, count: w * h) }
        subscript(x: Int, y: Int) -> UInt8 {
            get { a[y * w + x] }
            set { a[y * w + x] = newValue }
        }
        func dilate(_ r: Int) -> Grid {
            var t = Grid(w, h), o = Grid(w, h)
            for y in 0..<h { for x in 0..<w where a[y * w + x] != 0 {
                for xx in max(0, x - r)...min(w - 1, x + r) { t.a[y * w + xx] = 1 } } }
            for y in 0..<h { for x in 0..<w where t.a[y * w + x] != 0 {
                for yy in max(0, y - r)...min(h - 1, y + r) { o.a[yy * w + x] = 1 } } }
            return o
        }
        func inverted() -> Grid { var g = self; for i in 0..<a.count { g.a[i] = a[i] == 0 ? 1 : 0 }; return g }
        func erode(_ r: Int) -> Grid { inverted().dilate(r).inverted() }
        func close(_ r: Int) -> Grid { dilate(r).erode(r) }
    }

    static func compute(points: [SIMD3<Float>], camera: simd_float4x4?) -> Result? {
        guard points.count > 1000 else { return nil }
        // chão: moda das alturas na metade inferior
        var ymin = Float.greatestFiniteMagnitude, ymax = -Float.greatestFiniteMagnitude
        var xmin = Float.greatestFiniteMagnitude, xmax = -Float.greatestFiniteMagnitude
        var zmin = Float.greatestFiniteMagnitude, zmax = -Float.greatestFiniteMagnitude
        for p in points {
            ymin = min(ymin, p.y); ymax = max(ymax, p.y)
            xmin = min(xmin, p.x); xmax = max(xmax, p.x); zmin = min(zmin, p.z); zmax = max(zmax, p.z)
        }
        let nb = max(1, Int((ymax - ymin) / 0.01) + 1)
        var hist = [Int](repeating: 0, count: nb)
        for p in points { hist[min(nb - 1, Int((p.y - ymin) / 0.01))] += 1 }
        var best = 0
        for i in 0..<(nb / 2 + 1) where hist[i] > hist[best] { best = i }
        let floor = ymin + Float(best) * 0.01

        let cs: Float = 0.05
        let W = Int((xmax - xmin) / cs) + 3, H = Int((zmax - zmin) / cs) + 3
        guard W * H < 4_000_000 else { return nil }
        var F = Grid(W, H), B = Grid(W, H), A = Grid(W, H)
        for p in points {
            let h = p.y - floor
            guard h < 2.2 else { continue }
            let x = Int((p.x - xmin) / cs), y = Int((p.z - zmin) / cs)
            A[x, y] = 1
            if abs(h) < 0.06 { F[x, y] = 1 } else if h > 0.15 { B[x, y] = 1 }
        }
        // zona interior = chão + objetos, fechada; só manchas > 0,5 m²; buracos preenchidos
        var R = Grid(W, H)
        for i in 0..<R.a.count { R.a[i] = (F.a[i] | B.a[i]) }
        R = R.close(4)
        var lab = [Int32](repeating: 0, count: W * H)
        var keep = Grid(W, H)
        var cur: Int32 = 0
        for s in 0..<(W * H) where R.a[s] != 0 && lab[s] == 0 {
            cur += 1; var stack = [s]; var comp: [Int] = []; lab[s] = cur
            while let c = stack.popLast() {
                comp.append(c)
                let x = c % W, y = c / W
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < W, ny < H else { continue }
                    let n = ny * W + nx
                    if R.a[n] != 0 && lab[n] == 0 { lab[n] = cur; stack.append(n) }
                }
            }
            if comp.count > 200 { for c in comp { keep.a[c] = 1 } }
        }
        // preencher buracos: o que não é alcançável a partir da margem fica dentro
        var outside = Grid(W, H)
        var stack: [Int] = []
        for x in 0..<W { stack.append(x); stack.append((H - 1) * W + x) }
        for y in 0..<H { stack.append(y * W); stack.append(y * W + W - 1) }
        while let c = stack.popLast() {
            if outside.a[c] != 0 || keep.a[c] != 0 { continue }
            outside.a[c] = 1
            let x = c % W, y = c / W
            if x > 0 { stack.append(c - 1) }; if x < W - 1 { stack.append(c + 1) }
            if y > 0 { stack.append(c - W) }; if y < H - 1 { stack.append(c + W) }
        }
        let inside = outside.inverted()
        let er = inside.erode(1)
        let near = B.dilate(3)
        var front = Grid(W, H)
        for i in 0..<front.a.count where inside.a[i] != 0 && er.a[i] == 0 && near.a[i] == 0 { front.a[i] = 1 }
        // agrupar e contar zonas ≥ 25 cm
        var fl = [Int32](repeating: 0, count: W * H); var zones: [[Int]] = []; cur = 0
        for s in 0..<(W * H) where front.a[s] != 0 && fl[s] == 0 {
            cur += 1; var st = [s]; var comp: [Int] = []; fl[s] = cur
            while let c = st.popLast() {
                comp.append(c)
                let x = c % W, y = c / W
                for dy in -1...1 { for dx in -1...1 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < W, ny < H else { continue }
                    let n = ny * W + nx
                    if front.a[n] != 0 && fl[n] == 0 { fl[n] = cur; st.append(n) }
                } }
            }
            if comp.count >= 5 { zones.append(comp) }
        }

        // desenho (norte = mundo −Z = para cima)
        let px: CGFloat = max(2, min(6, 900 / CGFloat(max(W, H))))
        let size = CGSize(width: CGFloat(W) * px, height: CGFloat(H) * px + 40)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { (ctx: UIGraphicsImageRendererContext) -> Void in
            draw(ctx.cgContext, size: size, W: W, H: H, px: px, B: B.a, F: F.a, A: A.a, zones: zones,
                 camera: camera, xmin: xmin, zmin: zmin, cs: cs)
        }
        return Result(image: img, openZones: zones.count)
    }

    private static func draw(_ g: CGContext, size: CGSize, W: Int, H: Int, px: CGFloat, B: [UInt8], F: [UInt8], A: [UInt8],
                             zones: [[Int]], camera: simd_float4x4?, xmin: Float, zmin: Float, cs: Float) {
        func cell(_ i: Int, _ c: UIColor) {
            c.setFill()
            let x = CGFloat(i % W) * px
            let y = CGFloat(i / W) * px + 40
            g.fill(CGRect(x: x, y: y, width: px, height: px))
        }
        UIColor(white: 0.12, alpha: 1).setFill(); g.fill(CGRect(origin: .zero, size: size))
        let chao = UIColor(white: 0.55, alpha: 1), outro = UIColor(white: 0.3, alpha: 1)
        for i in 0..<(W * H) {
            if B[i] != 0 { cell(i, .white) } else if F[i] != 0 { cell(i, chao) } else if A[i] != 0 { cell(i, outro) }
        }
        for z in zones {
            var sx = 0, sy = 0
            for c in z { cell(c, .systemRed); sx += c % W; sy += c / W }
            let n = CGFloat(z.count)
            let cx: CGFloat = CGFloat(sx) / n * px
            let cy: CGFloat = CGFloat(sy) / n * px + 40
            UIColor.systemRed.setStroke(); g.setLineWidth(3)
            g.strokeEllipse(in: CGRect(x: cx - 18, y: cy - 18, width: 36, height: 36))
        }
        if let T = camera {
            let p = AnchoredCloud.position(T)
            let cx: CGFloat = CGFloat((p.x - xmin) / cs) * px
            let cy: CGFloat = CGFloat((p.z - zmin) / cs) * px + 40
            let f = SIMD2<Float>(-T.columns.2.x, -T.columns.2.z)
            let n: SIMD2<Float> = simd_length(f) > 0.01 ? simd_normalize(f) : SIMD2<Float>(0, -1)
            let ex: CGFloat = cx + CGFloat(n.x) * 30
            let ey: CGFloat = cy + CGFloat(n.y) * 30
            UIColor.systemBlue.setStroke(); g.setLineWidth(4)
            g.move(to: CGPoint(x: cx, y: cy)); g.addLine(to: CGPoint(x: ex, y: ey)); g.strokePath()
            UIColor.systemBlue.setFill(); g.fillEllipse(in: CGRect(x: cx - 8, y: cy - 8, width: 16, height: 16))
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 18), .foregroundColor: UIColor.white]
        let escala = Int(px / CGFloat(cs))
        ("N ↑   1 m = \(escala) px" as NSString).draw(at: CGPoint(x: 10, y: 10), withAttributes: attrs)
    }
}

/// Ecrã que mostra o mapa de cobertura durante a captura.
final class CoverageViewController: UIViewController {
    private let result: CoverageMap.Result
    init(result: CoverageMap.Result) { self.result = result; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        let scroll = UIScrollView(); scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 5
        let iv = UIImageView(image: result.image); iv.contentMode = .scaleAspectFit
        let info = UILabel(); info.numberOfLines = 0; info.textColor = .white; info.font = .systemFont(ofSize: 15)
        let n = result.openZones
        info.text = (n == 0 ? "✓ Sem limites abertos detetados." : "⚠︎ \(n) zona\(n == 1 ? "" : "s") por fechar (círculos vermelhos): chão captado sem parede ao lado. Aponte para lá antes de sair da divisão (pode ser uma porta para o exterior).")
            + "\nBranco = paredes e objetos · cinzento = chão · azul = você. Olhe também para cantos e paredes interrompidas."
        let close = UIButton(type: .system)
        var c = UIButton.Configuration.filled(); c.title = "Voltar ao levantamento"; c.cornerStyle = .capsule
        close.configuration = c
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        [scroll, info, close].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        iv.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(iv)
        scroll.delegate = self
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: info.topAnchor, constant: -8),
            iv.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            iv.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            iv.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            iv.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            iv.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            iv.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            info.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            info.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            info.bottomAnchor.constraint(equalTo: close.topAnchor, constant: -12),
            close.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            close.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
    }
}

extension CoverageViewController: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { scrollView.subviews.first { $0 is UIImageView } }
}
