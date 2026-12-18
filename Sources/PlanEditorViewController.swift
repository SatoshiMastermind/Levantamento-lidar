import UIKit
import ARKit
import simd

/// Fim de levantamento: mostra a planta, deixa escolher o sentido de cada porta e pede as medidas
/// mestras do laser (escritas à mão ou recebidas por Bluetooth do Bosch). Depois gera os ficheiros.
final class PlanEditorViewController: UITableViewController, UITextFieldDelegate {

    private var built: SurveyExporter.Built
    private let folder: URL
    private let cloud: AnchoredCloud?
    private let anchors: [ARAnchor]
    private let meshes: [ARMeshAnchor]
    private let loopClosed: Bool
    private let depthAvailable: Bool

    private var laserText: [String]
    private var laserSource: [String]
    private var fields: [Int: UITextField] = [:]
    private var activeField: Int?
    private let planImageView = UIImageView()
    private let laser = BoschLaser.shared
    private let workQueue = DispatchQueue(label: "pt.levantamento.export", qos: .userInitiated)

    private enum Section: Int, CaseIterable { case plan, doors, measures, finish }

    init(built: SurveyExporter.Built, folder: URL, cloud: AnchoredCloud?, anchors: [ARAnchor],
         meshes: [ARMeshAnchor], loopClosed: Bool, depthAvailable: Bool) {
        self.built = built
        self.folder = folder
        self.cloud = cloud
        self.anchors = anchors
        self.meshes = meshes
        self.loopClosed = loopClosed
        self.depthAvailable = depthAvailable
        self.laserText = Array(repeating: "", count: built.plan.paredes.count)
        self.laserSource = Array(repeating: "manual", count: built.plan.paredes.count)
        super.init(style: .insetGrouped)
        // Sentido das portas: começa pela estimativa automática (abre para o interior, dobradiça no início)
        for i in built.plan.portas.indices where self.built.plan.portas[i].lado == nil {
            let p = self.built.plan.portas[i]
            self.built.plan.portas[i].lado = PlanDrawing.inwardSide(a: SIMD2(p.a[0], p.a[1]), b: SIMD2(p.b[0], p.b[1]), plan: built.plan)
            self.built.plan.portas[i].dobradica = "a"
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) não usado") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Rever levantamento"
        navigationItem.hidesBackButton = true
        tableView.keyboardDismissMode = .interactive
        planImageView.contentMode = .scaleAspectFit
        planImageView.backgroundColor = .white
        planImageView.layer.cornerRadius = 8
        planImageView.clipsToBounds = true
        planImageView.isUserInteractionEnabled = true
        planImageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openZoom)))
        redrawPlan()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        laser.onChange = { [weak self] in
            self?.tableView.reloadSections(IndexSet(integer: Section.measures.rawValue), with: .none)
        }
        laser.onMeasurement = { [weak self] m in self?.receiveLaser(m) }
    }

    // MARK: - Planta

    private var highlighted: Int?

    /// Primitivas para o ecrã do iPhone: identificadores maiores e parede ativa a vermelho.
    private func screenPrimitives(highlight: Int?) -> [Primitive] {
        var prims: [Primitive] = PlanDrawing.primitives(for: built.plan).map { p in
            if case .text(let layer, let at, let h, let ang, let value) = p, layer == "IDS" || layer == "COTAS" {
                return .text(layer: layer, at: at, height: h * 2.2, angleDeg: ang, value: value)
            }
            return p
        }
        if let i = highlight, i < built.plan.paredes.count {
            let w = built.plan.paredes[i]
            let a = SIMD2(w.a[0], w.a[1]), b = SIMD2(w.b[0], w.b[1])
            for k in -2...2 {
                let d = simd_normalize(b - a), n = SIMD2(-d.y, d.x) * (Double(k) * 0.015)
                prims.append(.line(layer: "DESTAQUE", a: a + n, b: b + n))
            }
            prims.append(.text(layer: "DESTAQUE", at: (a + b) / 2 + SIMD2(0, 0.25), height: 0.35, angleDeg: 0, value: w.id))
        }
        return prims
    }

    private func redrawPlan() {
        let prims = screenPrimitives(highlight: highlighted)
        let (lo, hi) = PlanDrawing.bounds(prims)
        let size = CGSize(width: 1000, height: 900)
        let margin = 40.0, header = 50.0
        let w = max(hi.x - lo.x, 0.5), h = max(hi.y - lo.y, 0.5)
        let scale = min((Double(size.width) - 2 * margin) / w, (Double(size.height) - 2 * margin - header) / h)
        let frame = PDFPlanWriter.Frame(lo: lo, scale: scale, originX: margin, originY: Double(size.height) - margin)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            PDFPlanWriter.drawPage(ctx.cgContext, prims: prims, frame: frame, title: "Pré-visualização", margin: margin)
        }
        planImageView.image = img
    }

    @objc private func openZoom() {
        guard let img = planImageView.image else { return }
        let z = PlanZoomViewController(image: img)
        z.modalPresentationStyle = .fullScreen
        present(z, animated: true)
    }

    /// Miniatura da planta com uma parede a vermelho (para saber qual medir sem ler identificadores).
    private var thumbCache: [Int: UIImage] = [:]
    private func wallThumb(_ i: Int) -> UIImage {
        if let t = thumbCache[i] { return t }
        let size = CGSize(width: 64, height: 64)
        var lo = SIMD2<Double>(repeating: .greatestFiniteMagnitude), hi = -lo
        for w in built.plan.paredes { for p in [w.a, w.b] { let v = SIMD2(p[0], p[1]); lo = pointwiseMin(lo, v); hi = pointwiseMax(hi, v) } }
        let span = max(hi.x - lo.x, hi.y - lo.y, 0.5)
        let sc = (Double(size.width) - 8) / span
        func pt(_ p: [Double]) -> CGPoint {
            CGPoint(x: 4 + (p[0] - lo.x) * sc, y: Double(size.height) - 4 - (p[1] - lo.y) * sc)
        }
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            UIColor.secondarySystemBackground.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            cg.setLineCap(.round)
            for (k, w) in built.plan.paredes.enumerated() where k != i {
                cg.setStrokeColor(UIColor.tertiaryLabel.cgColor); cg.setLineWidth(1.5)
                cg.move(to: pt(w.a)); cg.addLine(to: pt(w.b)); cg.strokePath()
            }
            let w = built.plan.paredes[i]
            cg.setStrokeColor(UIColor.systemRed.cgColor); cg.setLineWidth(5)
            cg.move(to: pt(w.a)); cg.addLine(to: pt(w.b)); cg.strokePath()
        }
        thumbCache[i] = img
        return img
    }

    // MARK: - Portas (4 variantes)

    /// Tipos de porta e variantes possíveis para cada um.
    static let doorKinds: [(String, String)] = [("simples", "1 folha"), ("dupla", "2 folhas"), ("correr", "Correr"), ("sacada", "Sacada")]
    private static func variants(for kind: String) -> [(String, Int)] {
        (kind == "dupla" || kind == "sacada") ? [("a", 1), ("a", -1)] : [("a", 1), ("a", -1), ("b", 1), ("b", -1)]
    }

    private func variantImage(door p: PlanOpening, kind: String, hinge: String, side: Int, selected: Bool) -> UIImage {
        let size = CGSize(width: 56, height: 56)
        let theta = atan2(p.b[1] - p.a[1], p.b[0] - p.a[0])
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.scaleBy(x: 1, y: -1)                       // Y da planta para cima
            cg.rotate(by: CGFloat(theta))                 // porta ao longo do eixo X local
            let u: CGFloat = 11
            let color = selected ? UIColor.systemBlue : UIColor.label
            cg.setStrokeColor(UIColor.secondaryLabel.cgColor)
            cg.setLineWidth(4)
            cg.move(to: CGPoint(x: -2.3 * u, y: 0)); cg.addLine(to: CGPoint(x: -u, y: 0))
            cg.move(to: CGPoint(x: u, y: 0)); cg.addLine(to: CGPoint(x: 2.3 * u, y: 0))
            cg.strokePath()
            cg.setStrokeColor(color.cgColor)
            let sgn = CGFloat(side)

            func leaf(hx: CGFloat, fx: CGFloat, r: CGFloat) {
                cg.setLineWidth(2)
                cg.move(to: CGPoint(x: hx, y: 0)); cg.addLine(to: CGPoint(x: hx, y: sgn * r)); cg.strokePath()
                cg.setLineWidth(1)
                let start = atan2(CGFloat(0), fx - hx), end = atan2(sgn * r, CGFloat(0))
                cg.addArc(center: CGPoint(x: hx, y: 0), radius: r, startAngle: start, endAngle: end,
                          clockwise: (fx > hx) == (side < 0))
                cg.strokePath()
            }
            switch kind {
            case "dupla", "sacada":
                leaf(hx: -u, fx: 0, r: u)
                leaf(hx: u, fx: 0, r: u)
                if kind == "sacada" {
                    cg.setLineWidth(1)
                    cg.move(to: CGPoint(x: -u, y: 0)); cg.addLine(to: CGPoint(x: u, y: 0)); cg.strokePath()
                }
            case "correr":
                let off = sgn * 0.35 * u
                cg.setLineWidth(3)
                cg.move(to: CGPoint(x: -u, y: off)); cg.addLine(to: CGPoint(x: u, y: off)); cg.strokePath()
                let dir: CGFloat = hinge == "b" ? 1 : -1
                cg.setLineWidth(1)
                cg.move(to: CGPoint(x: 0, y: off * 2.6)); cg.addLine(to: CGPoint(x: dir * 1.6 * u, y: off * 2.6)); cg.strokePath()
                cg.move(to: CGPoint(x: dir * 1.6 * u, y: off * 2.6)); cg.addLine(to: CGPoint(x: dir * 1.2 * u, y: off * 2.6 + 0.3 * u)); cg.strokePath()
                cg.move(to: CGPoint(x: dir * 1.6 * u, y: off * 2.6)); cg.addLine(to: CGPoint(x: dir * 1.2 * u, y: off * 2.6 - 0.3 * u)); cg.strokePath()
            default:
                leaf(hx: hinge == "a" ? -u : u, fx: hinge == "a" ? u : -u, r: 2 * u)
            }
        }
    }

    private func refreshDoorSegments(_ seg: UISegmentedControl, door i: Int) {
        let p = built.plan.portas[i]
        let kind = p.subtipo ?? "simples"
        let vars = Self.variants(for: kind)
        let current = vars.firstIndex(where: { $0.0 == (p.dobradica ?? "a") && $0.1 == (p.lado ?? 1) })
            ?? vars.firstIndex(where: { $0.1 == (p.lado ?? 1) }) ?? 0
        seg.removeAllSegments()
        for (k, v) in vars.enumerated() {
            seg.insertSegment(with: variantImage(door: p, kind: kind, hinge: v.0, side: v.1, selected: k == current)
                                .withRenderingMode(.alwaysOriginal), at: k, animated: false)
        }
        seg.selectedSegmentIndex = current
    }

    @objc private func doorChanged(_ seg: UISegmentedControl) {
        let i = seg.tag
        let kind = built.plan.portas[i].subtipo ?? "simples"
        let v = Self.variants(for: kind)[seg.selectedSegmentIndex]
        built.plan.portas[i].dobradica = v.0
        built.plan.portas[i].lado = v.1
        refreshDoorSegments(seg, door: i)
        redrawPlan()
    }

    @objc private func doorKindChanged(_ seg: UISegmentedControl) {
        let i = seg.tag - 5000
        built.plan.portas[i].subtipo = Self.doorKinds[seg.selectedSegmentIndex].0
        if let cell = tableView.cellForRow(at: IndexPath(row: i, section: Section.doors.rawValue)),
           let v = cell.contentView.viewWithTag(i + 10000) as? UISegmentedControl {
            refreshDoorSegments(v, door: i)
        }
        redrawPlan()
    }

    // MARK: - Medidas mestras

    private func parse(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    private func diffText(_ i: Int) -> (String, UIColor) {
        guard let laserV = parse(laserText[i]) else { return ("", .secondaryLabel) }
        let d = (built.plan.paredes[i].comprimento - laserV) * 100
        let txt = String(format: "%+.1f cm", d).replacingOccurrences(of: ".", with: ",")
        if abs(d) <= 2 { return ("✓ \(txt)", .systemGreen) }
        if abs(d) <= 5 { return ("⚠︎ \(txt)", .systemOrange) }
        return ("✗ \(txt) — confirme ou repita o scan", .systemRed)
    }

    private func receiveLaser(_ m: Double) {
        let target = activeField ?? laserText.firstIndex(where: { $0.isEmpty })
        guard let i = target else { return }
        laserText[i] = String(format: "%.3f", m).replacingOccurrences(of: ".", with: ",")
        laserSource[i] = "bluetooth"
        let next = laserText.indices.first(where: { $0 > i && laserText[$0].isEmpty })
        tableView.reloadRows(at: [IndexPath(row: i + 1, section: Section.measures.rawValue)], with: .none)
        if let n = next {
            activeField = n
            tableView.scrollToRow(at: IndexPath(row: n + 1, section: Section.measures.rawValue), at: .middle, animated: true)
            fields[n]?.becomeFirstResponder()
        }
    }

    @objc private func fieldChanged(_ f: UITextField) {
        laserText[f.tag] = f.text ?? ""
        laserSource[f.tag] = "manual"
        if let cell = tableView.cellForRow(at: IndexPath(row: f.tag + 1, section: Section.measures.rawValue)),
           let label = cell.contentView.viewWithTag(9000 + f.tag) as? UILabel {
            let (t, c) = diffText(f.tag); label.text = t; label.textColor = c
        }
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        activeField = textField.tag
        highlighted = textField.tag
        redrawPlan()
    }

    // MARK: - Tabela

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .plan: return "Planta"
        case .doors: return built.plan.portas.isEmpty ? nil : "Portas: tipo e sentido de abertura"
        case .measures: return "Medidas mestras (laser)"
        case .finish: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .doors: return built.plan.portas.isEmpty ? nil : "Escolha o tipo (1 folha, 2 folhas, correr ou sacada) e depois o desenho igual à porta real. Na de correr, a seta indica para onde desliza. Toque na planta para a ampliar."
        case .measures: return "Meça pelo menos 2 paredes por divisão, uma em cada sentido, parede a parede a meia altura. Com o Bosch ligado, cada disparo preenche o campo ativo e passa ao seguinte."
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .plan: return 1
        case .doors: return built.plan.portas.count
        case .measures: return built.plan.paredes.count + 1
        case .finish: return 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let cv = cell.contentView
        switch Section(rawValue: indexPath.section)! {

        case .plan:
            planImageView.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(planImageView)
            NSLayoutConstraint.activate([
                planImageView.topAnchor.constraint(equalTo: cv.topAnchor, constant: 8),
                planImageView.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -8),
                planImageView.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 8),
                planImageView.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -8),
                planImageView.heightAnchor.constraint(equalTo: planImageView.widthAnchor, multiplier: 0.9)
            ])

        case .doors:
            let i = indexPath.row
            let p = built.plan.portas[i]
            let label = UILabel()
            label.text = "\(p.id)\n\(String(format: "%.2f", p.largura).replacingOccurrences(of: ".", with: ",")) m"
            label.numberOfLines = 2
            label.font = .preferredFont(forTextStyle: .subheadline)
            let kindSeg = UISegmentedControl(items: Self.doorKinds.map { $0.1 })
            kindSeg.selectedSegmentIndex = Self.doorKinds.firstIndex(where: { $0.0 == (p.subtipo ?? "simples") }) ?? 0
            kindSeg.tag = 5000 + i
            kindSeg.addTarget(self, action: #selector(doorKindChanged(_:)), for: .valueChanged)
            let seg = UISegmentedControl()
            seg.tag = i + 10000
            refreshDoorSegments(seg, door: i)
            seg.addTarget(self, action: #selector(doorChanged(_:)), for: .valueChanged)
            let right = UIStackView(arrangedSubviews: [kindSeg, seg])
            right.axis = .vertical
            right.spacing = 8
            let row = UIStackView(arrangedSubviews: [label, right])
            row.spacing = 12
            row.alignment = .center
            row.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(row)
            label.widthAnchor.constraint(equalToConstant: 56).isActive = true
            seg.heightAnchor.constraint(equalToConstant: 60).isActive = true
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cv.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -8),
                row.leadingAnchor.constraint(equalTo: cv.layoutMarginsGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.layoutMarginsGuide.trailingAnchor)
            ])

        case .measures: return "Medidas mestras (laser)"
        case .finish: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .doors: return built.plan.portas.isEmpty ? nil : "Escolha o tipo (1 folha, 2 folhas, correr ou sacada) e depois o desenho igual à porta real. Na de correr, a seta indica para onde desliza. Toque na planta para a ampliar."
        case .measures: return "Meça pelo menos 2 paredes por divisão, uma em cada sentido, parede a parede a meia altura. Com o Bosch ligado, cada disparo preenche o campo ativo e passa ao seguinte."
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .plan: return 1
        case .doors: return built.plan.portas.count
        case .measures: return built.plan.paredes.count + 1
        case .finish: return 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let cv = cell.contentView
        switch Section(rawValue: indexPath.section)! {

        case .plan:
            planImageView.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(planImageView)
            NSLayoutConstraint.activate([
                planImageView.topAnchor.constraint(equalTo: cv.topAnchor, constant: 8),
                planImageView.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -8),
                planImageView.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 8),
                planImageView.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -8),
                planImageView.heightAnchor.constraint(equalTo: planImageView.widthAnchor, multiplier: 0.9)
            ])

        case .doors:
            let i = indexPath.row
            let p = built.plan.portas[i]
            let label = UILabel()
            label.text = "\(p.id)\n\(String(format: "%.2f", p.largura).replacingOccurrences(of: ".", with: ",")) m"
            label.numberOfLines = 2
            label.font = .preferredFont(forTextStyle: .subheadline)
            let seg = UISegmentedControl()
            let current = Self.variants.firstIndex(where: { $0.0 == (p.dobradica ?? "a") && $0.1 == (p.lado ?? 1) }) ?? 0
            for (k, v) in Self.variants.enumerated() {
                seg.insertSegment(with: variantImage(door: p, hinge: v.0, side: v.1, selected: k == current)
                                    .withRenderingMode(.alwaysOriginal), at: k, animated: false)
            }
            seg.selectedSegmentIndex = current
            seg.tag = i
            seg.addTarget(self, action: #selector(doorChanged(_:)), for: .valueChanged)
            let row = UIStackView(arrangedSubviews: [label, seg])
            row.spacing = 12
            row.alignment = .center
            row.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(row)
            label.widthAnchor.constraint(equalToConstant: 64).isActive = true
            seg.heightAnchor.constraint(equalToConstant: 60).isActive = true
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cv.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -8),
                row.leadingAnchor.constraint(equalTo: cv.layoutMarginsGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.layoutMarginsGuide.trailingAnchor)
            ])

        case .measures:
            if indexPath.row == 0 {
                var conf = UIListContentConfiguration.subtitleCell()
                conf.text = "Medidor Bosch: \(laser.state.rawValue)"
                conf.secondaryText = laser.deviceName
                cell.contentConfiguration = conf
                let b = UIButton(type: .system)
                b.setTitle(laser.state == .ready ? "Desligar" : "Ligar", for: .normal)
                b.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    if self.laser.state == .ready { self.laser.disconnect() } else { self.laser.connect() }
                }, for: .touchUpInside)
                b.sizeToFit()
                cell.accessoryView = b
                return cell
            }
            let i = indexPath.row - 1
            let w = built.plan.paredes[i]
            let name = UILabel()
            name.text = "\(w.id) · DIV. \(w.divisao)\nscan \(String(format: "%.3f", w.comprimento).replacingOccurrences(of: ".", with: ",")) m"
            name.numberOfLines = 2
            name.font = .preferredFont(forTextStyle: .subheadline)
            let f = UITextField()
            f.placeholder = "laser (m)"
            f.keyboardType = .decimalPad
            f.borderStyle = .roundedRect
            f.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
            f.text = laserText[i]
            f.tag = i
            f.delegate = self
            f.addTarget(self, action: #selector(fieldChanged(_:)), for: .editingChanged)
            fields[i] = f
            let diff = UILabel()
            diff.tag = 9000 + i
            diff.font = .preferredFont(forTextStyle: .caption1)
            diff.numberOfLines = 2
            let (t, c) = diffText(i); diff.text = t; diff.textColor = c
            let right = UIStackView(arrangedSubviews: [f, diff])
            right.axis = .vertical
            right.spacing = 2
            let thumb = UIImageView(image: wallThumb(i))
            thumb.layer.cornerRadius = 6
            thumb.clipsToBounds = true
            thumb.widthAnchor.constraint(equalToConstant: 64).isActive = true
            thumb.heightAnchor.constraint(equalToConstant: 64).isActive = true
            let row = UIStackView(arrangedSubviews: [thumb, name, right])
            row.spacing = 12
            row.alignment = .center
            row.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(row)
            f.widthAnchor.constraint(equalToConstant: 110).isActive = true
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: cv.topAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -8),
                row.leadingAnchor.constraint(equalTo: cv.layoutMarginsGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cv.layoutMarginsGuide.trailingAnchor)
            ])

        case .finish:
            var conf = UIButton.Configuration.filled()
            conf.title = "Gerar planta e partilhar"
            conf.cornerStyle = .large
            conf.buttonSize = .large
            let b = UIButton(configuration: conf, primaryAction: UIAction { [weak self] _ in self?.generate() })
            b.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(b)
            NSLayoutConstraint.activate([
                b.topAnchor.constraint(equalTo: cv.topAnchor, constant: 8),
                b.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -8),
                b.leadingAnchor.constraint(equalTo: cv.layoutMarginsGuide.leadingAnchor),
                b.trailingAnchor.constraint(equalTo: cv.layoutMarginsGuide.trailingAnchor)
            ])
        }
        return cell
    }

    // MARK: - Gerar

    private func generate() {
        view.endEditing(true)
        var measures: [MasterMeasure] = []
        for (i, w) in built.plan.paredes.enumerated() {
            if let v = parse(laserText[i]), v > 0 {
                measures.append(MasterMeasure(parede: w.id, scan: w.comprimento, laser: v, origem: laserSource[i]))
            }
        }
        built.plan.medidasMestras = measures

        let wait = UIAlertController(title: "A gerar ficheiros…", message: "Planta, nuvem corrigida e ZIP.", preferredStyle: .alert)
        present(wait, animated: true)
        let b = built, folder = folder, cloud = cloud, anchors = anchors, meshes = meshes
        let loop = loopClosed, depth = depthAvailable
        workQueue.async {
            let result: Result<ExportResult, Error> = Result {
                try SurveyExporter.write(b, folder: folder, cloud: cloud, anchors: anchors,
                                         meshAnchors: meshes, loopClosed: loop, depthAvailable: depth)
            }
            DispatchQueue.main.async { [weak self] in
                wait.dismiss(animated: true) {
                    switch result {
                    case .success(let r): self?.share(r)
                    case .failure(let e):
                        let a = UIAlertController(title: "Erro", message: e.localizedDescription, preferredStyle: .alert)
                        a.addAction(UIAlertAction(title: "OK", style: .default))
                        self?.present(a, animated: true)
                    }
                }
            }
        }
    }

    private func share(_ result: ExportResult) {
        let activity = UIActivityViewController(activityItems: result.shareItems, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = view
        activity.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
        activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
            let done = UIAlertController(title: "Levantamento guardado",
                                         message: "\(result.summary)\n\nFicheiros › No meu iPhone › Levantamento LiDAR › \(result.folder.lastPathComponent)",
                                         preferredStyle: .alert)
            done.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                self?.navigationController?.popToRootViewController(animated: true)
            })
            self?.present(done, animated: true)
        }
        present(activity, animated: true)
    }
}
