import Foundation
import UIKit
import simd

// MARK: - Primitivas de desenho (partilhadas pelo DXF e pelo PDF)

enum Primitive {
    case line(layer: String, a: SIMD2<Double>, b: SIMD2<Double>)
    case arc(layer: String, center: SIMD2<Double>, radius: Double, startDeg: Double, endDeg: Double)
    case text(layer: String, at: SIMD2<Double>, height: Double, angleDeg: Double, value: String)
}

struct LayerDef {
    let name: String
    let aci: Int          // cor AutoCAD (ACI)
    let uiColor: UIColor
}

enum PlanDrawing {

    static let layers: [LayerDef] = [
        LayerDef(name: "PAREDES", aci: 7, uiColor: .black),
        LayerDef(name: "PORTAS", aci: 3, uiColor: UIColor(red: 0, green: 0.55, blue: 0, alpha: 1)),
        LayerDef(name: "JANELAS", aci: 5, uiColor: .systemBlue),
        LayerDef(name: "ABERTURAS", aci: 4, uiColor: .systemTeal),
        LayerDef(name: "MOBILIARIO", aci: 8, uiColor: .gray),
        LayerDef(name: "COTAS", aci: 1, uiColor: .systemRed),
        LayerDef(name: "IDS", aci: 6, uiColor: .systemPurple),
        LayerDef(name: "TEXTO", aci: 2, uiColor: .darkGray),
        LayerDef(name: "DESTAQUE", aci: 1, uiColor: .systemRed)
    ]

    static func primitives(for plan: PlanModel) -> [Primitive] {
        var out: [Primitive] = []
        func v(_ a: [Double]) -> SIMD2<Double> { SIMD2(a[0], a[1]) }

        let roomCenters = plan.divisoes.map { v($0.centro) }
        let wallMids = plan.paredes.map { (v($0.a) + v($0.b)) / 2 }
        let globalCenter = wallMids.isEmpty ? SIMD2<Double>(0, 0) : wallMids.reduce(.zero, +) / Double(wallMids.count)

        /// Normal unitária do segmento a→b, virada para o centro da divisão mais próxima (interior).
        func inwardNormal(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
            let d = simd_normalize(b - a)
            var n = SIMD2(-d.y, d.x)
            let mid = (a + b) / 2
            var target = globalCenter
            if !roomCenters.isEmpty {
                target = roomCenters.min(by: { simd_length($0 - mid) < simd_length($1 - mid) })!
            }
            if simd_dot(target - mid, n) < 0 { n = -n }
            return n
        }

        func readableAngle(_ d: SIMD2<Double>) -> Double {
            var deg = atan2(d.y, d.x) * 180 / .pi
            if deg > 90 { deg -= 180 }
            if deg <= -90 { deg += 180 }
            return deg
        }

        // Paredes (face interior medida pelo LiDAR) + cotas + identificadores
        for w in plan.paredes {
            let a = v(w.a), b = v(w.b)
            guard simd_length(b - a) > 0.01 else { continue }
            out.append(.line(layer: "PAREDES", a: a, b: b))

            let n = inwardNormal(a, b)
            let d = simd_normalize(b - a)
            let off = n * 0.35
            let da = a + off, db = b + off
            out.append(.line(layer: "COTAS", a: da, b: db))
            // linhas de chamada e traços oblíquos
            out.append(.line(layer: "COTAS", a: a + n * 0.05, b: da + n * 0.05))
            out.append(.line(layer: "COTAS", a: b + n * 0.05, b: db + n * 0.05))
            let tick = (d + n) / sqrt(2) * 0.05
            out.append(.line(layer: "COTAS", a: da - tick, b: da + tick))
            out.append(.line(layer: "COTAS", a: db - tick, b: db + tick))
            let mid = (da + db) / 2 + n * 0.05
            out.append(.text(layer: "COTAS", at: mid, height: 0.10, angleDeg: readableAngle(d),
                             value: String(format: "%.2f", w.comprimento)))
            out.append(.text(layer: "IDS", at: (a + b) / 2 - n * 0.15, height: 0.09, angleDeg: readableAngle(d),
                             value: w.id))
        }

        // Portas: vão + folha + arco (dobradiça e lado escolhidos no editor, ou estimados)
        for p in plan.portas {
            let a = v(p.a), b = v(p.b)
            let w = simd_length(b - a)
            guard w > 0.05 else { continue }
            let d = simd_normalize(b - a)
            let nPlus = SIMD2(-d.y, d.x)
            let n: SIMD2<Double> = p.lado.map { $0 >= 0 ? nPlus : -nPlus } ?? inwardNormal(a, b)
            out.append(.line(layer: "PORTAS", a: a, b: b))
            func leaf(_ hinge: SIMD2<Double>, _ free: SIMD2<Double>) {
                let r = simd_length(free - hinge)
                out.append(.line(layer: "PORTAS", a: hinge, b: hinge + n * r))
                let angF = atan2(free.y - hinge.y, free.x - hinge.x) * 180 / .pi
                let angN = atan2(n.y, n.x) * 180 / .pi
                var delta = angN - angF
                while delta > 180 { delta -= 360 }
                while delta <= -180 { delta += 360 }
                if delta > 0 {
                    out.append(.arc(layer: "PORTAS", center: hinge, radius: r, startDeg: angF, endDeg: angN))
                } else {
                    out.append(.arc(layer: "PORTAS", center: hinge, radius: r, startDeg: angN, endDeg: angF))
                }
            }
            let mid = (a + b) / 2
            switch p.subtipo ?? "simples" {
            case "dupla":
                leaf(a, mid); leaf(b, mid)
            case "sacada":
                leaf(a, mid); leaf(b, mid)
                out.append(.line(layer: "JANELAS", a: a + n * 0.02, b: b + n * 0.02))
                out.append(.line(layer: "JANELAS", a: a - n * 0.02, b: b - n * 0.02))
            case "correr":
                let off = n * 0.04
                out.append(.line(layer: "PORTAS", a: a + off, b: b + off))
                out.append(.line(layer: "PORTAS", a: a + off * 2, b: b + off * 2))
                let dirv = (p.dobradica == "b") ? d : -d
                let tip = mid + dirv * (w * 0.4) + off * 4
                out.append(.line(layer: "PORTAS", a: mid + off * 4, b: tip))
                out.append(.line(layer: "PORTAS", a: tip, b: tip - dirv * 0.08 + off))
                out.append(.line(layer: "PORTAS", a: tip, b: tip - dirv * 0.08 - off))
            default:
                let hinge = (p.dobradica == "b") ? b : a
                let free = (p.dobradica == "b") ? a : b
                leaf(hinge, free)
            }
            out.append(.text(layer: "IDS", at: (a + b) / 2 - n * 0.15, height: 0.08,
                             angleDeg: readableAngle(b - a),
                             value: "\(p.id) \(String(format: "%.2f", p.largura))x\(String(format: "%.2f", p.altura))"))
        }

        // Janelas: três linhas para o exterior
        for j in plan.janelas {
            let a = v(j.a), b = v(j.b)
            guard simd_length(b - a) > 0.05 else { continue }
            let out1 = -inwardNormal(a, b)
            out.append(.line(layer: "JANELAS", a: a, b: b))
            out.append(.line(layer: "JANELAS", a: a + out1 * 0.05, b: b + out1 * 0.05))
            out.append(.line(layer: "JANELAS", a: a + out1 * 0.10, b: b + out1 * 0.10))
            out.append(.line(layer: "JANELAS", a: a, b: a + out1 * 0.10))
            out.append(.line(layer: "JANELAS", a: b, b: b + out1 * 0.10))
            out.append(.text(layer: "IDS", at: (a + b) / 2 + out1 * 0.25, height: 0.08,
                             angleDeg: readableAngle(b - a),
                             value: "\(j.id) \(String(format: "%.2f", j.largura))x\(String(format: "%.2f", j.altura)) p\(String(format: "%.2f", j.peitoril))"))
        }

        // Aberturas sem porta: marcas nos extremos
        for o in plan.aberturas {
            let a = v(o.a), b = v(o.b)
            guard simd_length(b - a) > 0.05 else { continue }
            let n = inwardNormal(a, b) * 0.12
            out.append(.line(layer: "ABERTURAS", a: a - n, b: a + n))
            out.append(.line(layer: "ABERTURAS", a: b - n, b: b + n))
        }

        // Mobiliário
        for o in plan.objetos where o.cantos.count == 4 {
            let c = o.cantos.map(v)
            for i in 0..<4 { out.append(.line(layer: "MOBILIARIO", a: c[i], b: c[(i + 1) % 4])) }
            let ctr = c.reduce(.zero, +) / 4
            out.append(.text(layer: "MOBILIARIO", at: ctr, height: 0.08, angleDeg: 0, value: o.tipo))
        }

        // Divisões: nome, área, pé-direito
        for r in plan.divisoes {
            let c = v(r.centro)
            out.append(.text(layer: "TEXTO", at: c + SIMD2(0, 0.12), height: 0.18, angleDeg: 0, value: r.nome))
            if r.area > 0 {
                out.append(.text(layer: "TEXTO", at: c - SIMD2(0, 0.14), height: 0.12, angleDeg: 0,
                                 value: String(format: "A=%.2f m2  PD=%.2f", r.area, r.peDireito)))
            }
        }
        return out
    }

    /// Lado (+1/-1, relativo à normal (-dy,dx) de a→b) virado para o centro da divisão mais próxima.
    static func inwardSide(a: SIMD2<Double>, b: SIMD2<Double>, plan: PlanModel) -> Int {
        let d = simd_normalize(b - a)
        let n = SIMD2(-d.y, d.x)
        let mid = (a + b) / 2
        let target: SIMD2<Double>
        let centers = plan.divisoes.map { SIMD2($0.centro[0], $0.centro[1]) }
        if let c = centers.min(by: { simd_length($0 - mid) < simd_length($1 - mid) }) {
            target = c
        } else {
            let mids = plan.paredes.map { (SIMD2($0.a[0], $0.a[1]) + SIMD2($0.b[0], $0.b[1])) / 2 }
            target = mids.isEmpty ? mid : mids.reduce(.zero, +) / Double(mids.count)
        }
        return simd_dot(target - mid, n) >= 0 ? 1 : -1
    }

    static func bounds(_ prims: [Primitive]) -> (SIMD2<Double>, SIMD2<Double>) {
        var lo = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD2<Double>(repeating: -.greatestFiniteMagnitude)
        func add(_ p: SIMD2<Double>) { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        for p in prims {
            switch p {
            case .line(_, let a, let b): add(a); add(b)
            case .arc(_, let c, let r, _, _): add(c - SIMD2(r, r)); add(c + SIMD2(r, r))
            case .text(_, let at, _, _, _): add(at)
            }
        }
        if lo.x > hi.x { return (.zero, SIMD2(1, 1)) }
        return (lo, hi)
    }
}

// MARK: - DXF (R12 ASCII, unidades em metros — abre em AutoCAD, ZWCAD, BricsCAD, LibreCAD)

enum DXFWriter {
    static func write(_ plan: PlanModel, to url: URL) throws {
        let prims = PlanDrawing.primitives(for: plan)
        let (lo, hi) = PlanDrawing.bounds(prims)
        var s = ""
        s.reserveCapacity(prims.count * 120)
        func g(_ code: Int, _ value: String) { s += "\(code)\n\(value)\n" }
        func f(_ d: Double) -> String { String(format: "%.4f", d) }

        // HEADER
        g(0, "SECTION"); g(2, "HEADER")
        g(9, "$ACADVER"); g(1, "AC1009")
        g(9, "$INSUNITS"); g(70, "6")
        g(9, "$MEASUREMENT"); g(70, "1")
        g(9, "$EXTMIN"); g(10, f(lo.x)); g(20, f(lo.y)); g(30, "0.0")
        g(9, "$EXTMAX"); g(10, f(hi.x)); g(20, f(hi.y)); g(30, "0.0")
        g(0, "ENDSEC")

        // TABLES
        g(0, "SECTION"); g(2, "TABLES")
        g(0, "TABLE"); g(2, "LTYPE"); g(70, "1")
        g(0, "LTYPE"); g(2, "CONTINUOUS"); g(70, "0"); g(3, "Solid line"); g(72, "65"); g(73, "0"); g(40, "0.0")
        g(0, "ENDTAB")
        g(0, "TABLE"); g(2, "LAYER"); g(70, "\(PlanDrawing.layers.count + 1)")
        g(0, "LAYER"); g(2, "0"); g(70, "0"); g(62, "7"); g(6, "CONTINUOUS")
        for l in PlanDrawing.layers {
            g(0, "LAYER"); g(2, l.name); g(70, "0"); g(62, "\(l.aci)"); g(6, "CONTINUOUS")
        }
        g(0, "ENDTAB")
        g(0, "TABLE"); g(2, "STYLE"); g(70, "1")
        g(0, "STYLE"); g(2, "STANDARD"); g(70, "0"); g(40, "0.0"); g(41, "1.0"); g(50, "0.0"); g(71, "0"); g(42, "0.2"); g(3, "txt"); g(4, "")
        g(0, "ENDTAB")
        g(0, "ENDSEC")

        // ENTITIES
        g(0, "SECTION"); g(2, "ENTITIES")
        for p in prims {
            switch p {
            case .line(let layer, let a, let b):
                g(0, "LINE"); g(8, layer)
                g(10, f(a.x)); g(20, f(a.y)); g(30, "0.0")
                g(11, f(b.x)); g(21, f(b.y)); g(31, "0.0")
            case .arc(let layer, let c, let r, let sd, let ed):
                g(0, "ARC"); g(8, layer)
                g(10, f(c.x)); g(20, f(c.y)); g(30, "0.0")
                g(40, f(r)); g(50, f(sd)); g(51, f(ed))
            case .text(let layer, let at, let h, let ang, let value):
                g(0, "TEXT"); g(8, layer)
                g(10, f(at.x)); g(20, f(at.y)); g(30, "0.0")
                g(40, f(h)); g(1, ascii(value)); g(50, f(ang))
                g(72, "1")
                g(11, f(at.x)); g(21, f(at.y)); g(31, "0.0")
            }
        }
        g(0, "ENDSEC")
        g(0, "EOF")
        try s.data(using: .ascii, allowLossyConversion: true)!.write(to: url)
    }

    /// DXF R12 é ASCII: remove acentos para evitar caracteres estragados.
    private static func ascii(_ s: String) -> String {
        s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "pt_PT"))
    }
}

// MARK: - PDF A3 horizontal com a planta, para consulta imediata em obra

enum PDFPlanWriter {

    struct Frame {
        let lo: SIMD2<Double>
        let scale: Double
        let originX: Double
        let originY: Double   // base do desenho (Y do PDF cresce para baixo)

        func pt(_ p: SIMD2<Double>) -> CGPoint {
            let x: Double = originX + (p.x - lo.x) * scale
            let y: Double = originY - (p.y - lo.y) * scale
            return CGPoint(x: CGFloat(x), y: CGFloat(y))
        }
    }

    static func write(_ plan: PlanModel, title: String, to url: URL) throws {
        let prims: [Primitive] = PlanDrawing.primitives(for: plan)
        let (lo, hi) = PlanDrawing.bounds(prims)
        let page = CGRect(x: 0, y: 0, width: 1190.55, height: 841.89) // A3 horizontal (pt)
        let margin: Double = 40
        let headerH: Double = 50
        let drawW: Double = Double(page.width) - 2 * margin
        let drawH: Double = Double(page.height) - 2 * margin - headerH
        let w: Double = max(hi.x - lo.x, 0.5)
        let h: Double = max(hi.y - lo.y, 0.5)
        let scale: Double = min(drawW / w, drawH / h)
        let frame = Frame(lo: lo, scale: scale, originX: margin, originY: margin + headerH + drawH)

        let renderer = UIGraphicsPDFRenderer(bounds: page)
        try renderer.writePDF(to: url) { (ctx: UIGraphicsPDFRendererContext) -> Void in
            ctx.beginPage()
            drawPage(ctx.cgContext, prims: prims, frame: frame, title: title, margin: margin)
        }
    }

    private static func color(for layer: String) -> UIColor {
        PlanDrawing.layers.first(where: { $0.name == layer })?.uiColor ?? .black
    }

    static func drawPage(_ cg: CGContext, prims: [Primitive], frame: Frame, title: String, margin: Double) {
        let scaleText: String = String(format: "%.0f", frame.scale)
        let header: String = title + "   •   unidades: metros   •   escala gráfica: 1 m = " + scaleText + " pt   •   P# = paredes (para medidas mestras)"
        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: UIColor.black
        ]
        (header as NSString).draw(at: CGPoint(x: margin, y: margin), withAttributes: headerAttrs)

        // barra de escala de 1 m
        let barY: CGFloat = CGFloat(margin + 26)
        let barX0: CGFloat = CGFloat(margin)
        let barX1: CGFloat = CGFloat(margin + frame.scale)
        cg.setStrokeColor(UIColor.black.cgColor)
        cg.setLineWidth(2)
        cg.move(to: CGPoint(x: barX0, y: barY))
        cg.addLine(to: CGPoint(x: barX1, y: barY))
        cg.strokePath()
        let smallAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10)]
        ("1 m" as NSString).draw(at: CGPoint(x: barX1 + 6, y: barY - 7), withAttributes: smallAttrs)

        for p in prims {
            switch p {
            case .line(let layer, let a, let b):
                drawLine(cg, frame: frame, layer: layer, a: a, b: b)
            case .arc(let layer, let c, let r, let sd, let ed):
                drawArc(cg, frame: frame, layer: layer, center: c, radius: r, startDeg: sd, endDeg: ed)
            case .text(let layer, let at, let hgt, let ang, let value):
                drawText(cg, frame: frame, layer: layer, at: at, height: hgt, angleDeg: ang, value: value)
            }
        }
    }

    private static func drawLine(_ cg: CGContext, frame: Frame, layer: String, a: SIMD2<Double>, b: SIMD2<Double>) {
        cg.setStrokeColor(color(for: layer).cgColor)
        let width: CGFloat = (layer == "PAREDES") ? 1.6 : 0.6
        cg.setLineWidth(width)
        cg.move(to: frame.pt(a))
        cg.addLine(to: frame.pt(b))
        cg.strokePath()
    }

    private static func drawArc(_ cg: CGContext, frame: Frame, layer: String, center: SIMD2<Double>,
                                radius: Double, startDeg: Double, endDeg: Double) {
        cg.setStrokeColor(color(for: layer).cgColor)
        cg.setLineWidth(0.5)
        var e: Double = endDeg
        if e < startDeg { e += 360 }
        let steps = 24
        for i in 0...steps {
            let t: Double = Double(i) / Double(steps)
            let ang: Double = (startDeg + (e - startDeg) * t) * Double.pi / 180
            let q: SIMD2<Double> = center + SIMD2<Double>(cos(ang), sin(ang)) * radius
            if i == 0 { cg.move(to: frame.pt(q)) } else { cg.addLine(to: frame.pt(q)) }
        }
        cg.strokePath()
    }

    private static func drawText(_ cg: CGContext, frame: Frame, layer: String, at: SIMD2<Double>,
                                 height: Double, angleDeg: Double, value: String) {
        let size: CGFloat = CGFloat(max(height * frame.scale, 5))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size),
            .foregroundColor: color(for: layer)
        ]
        let str = value as NSString
        let sz: CGSize = str.size(withAttributes: attrs)
        let origin: CGPoint = frame.pt(at)
        let radians: CGFloat = CGFloat(-angleDeg * Double.pi / 180)
        cg.saveGState()
        cg.translateBy(x: origin.x, y: origin.y)
        cg.rotate(by: radians)
        str.draw(at: CGPoint(x: -sz.width / 2, y: -sz.height), withAttributes: attrs)
        cg.restoreGState()
    }
}
