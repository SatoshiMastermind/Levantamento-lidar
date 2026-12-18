import Foundation
import UIKit
import CoreBluetooth

/// Ligação Bluetooth (BLE) a medidores laser Bosch (PLR 30/40/50 C, GLM … C).
///
/// O protocolo não é publicado pela Bosch. Usamos o que a comunidade descobriu para os GLM:
/// serviço 02A6C0D0-…, característica 02A6C0D1-… (indicações), comando "auto-sync" C0 55 02 01 00 1A,
/// e medidas em frames "C0 55 10 …" com a distância em float32 little-endian no byte 7.
/// Como o PLR 50 C ainda não está confirmado, TODOS os bytes recebidos ficam registados para diagnóstico.
final class BoschLaser: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {

    static let shared = BoschLaser()

    static let glmService = CBUUID(string: "02A6C0D0-0451-4000-B000-FB3210111989")
    static let glmChar = CBUUID(string: "02A6C0D1-0451-4000-B000-FB3210111989")
    /// Protocolo "antigo" (GLM 50 C, PLR 30/40/50 C): serviço 5301, característica 4301 [write, indicate].
    static let oldService = CBUUID(string: "00005301-0000-0041-5253-534F46540000")
    static let autoSync: [UInt8] = [0xC0, 0x55, 0x02, 0x01, 0x00, 0x1A]

    enum State: String { case off = "Bluetooth desligado", idle = "Desligado", scanning = "À procura do medidor…",
                         connecting = "A ligar…", ready = "Ligado — dispare o laser" }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private(set) var state: State = .idle { didSet { notify() } }
    private(set) var deviceName: String?
    private(set) var log: [String] = []
    private(set) var lastMeasurement: Double?

    /// Chamado na thread principal com cada medida descodificada (metros).
    var onMeasurement: ((Double) -> Void)?
    /// Chamado na thread principal quando o estado ou o registo mudam.
    var onChange: (() -> Void)?

    private func notify() { DispatchQueue.main.async { self.onChange?() } }

    private func addLog(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
        log.append("\(f.string(from: Date()))  \(s)")
        if log.count > 2000 { log.removeFirst(log.count - 2000) }
        notify()
    }

    // MARK: - Ações

    func connect() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)   // começa em centralManagerDidUpdateState
        } else {
            startScan()
        }
    }

    func disconnect() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        central?.stopScan()
        peripheral = nil
        state = .idle
    }

    private func startScan() {
        guard let central, central.state == .poweredOn else { state = .off; return }
        state = .scanning
        addLog("A procurar dispositivos BLE (nomes com PLR, GLM ou Bosch)…")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func logText() -> String {
        "Registo Bluetooth — medidor \(deviceName ?? "?")\n" + log.joined(separator: "\n")
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        addLog("Estado do Bluetooth: \(central.state.rawValue)")
        if central.state == .poweredOn { startScan() } else { state = .off }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let upper = name.uppercased()
        let looksBosch = upper.contains("PLR") || upper.contains("GLM") || upper.contains("BOSCH")
            || services.contains(Self.glmService) || services.contains(Self.oldService)
        guard looksBosch, self.peripheral == nil else { return }
        addLog("Encontrado: \(name) RSSI \(RSSI) serviços \(services.map { $0.uuidString })")
        deviceName = name
        self.peripheral = peripheral
        peripheral.delegate = self
        central.stopScan()
        state = .connecting
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        addLog("Ligado a \(peripheral.name ?? "?"). A descobrir serviços…")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        addLog("Falha a ligar: \(error?.localizedDescription ?? "-")")
        self.peripheral = nil
        state = .idle
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        addLog("Desligado \(error.map { "(\($0.localizedDescription))" } ?? "")")
        self.peripheral = nil
        state = .idle
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for s in peripheral.services ?? [] {
            addLog("Serviço \(s.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            var props: [String] = []
            if c.properties.contains(.read) { props.append("read") }
            if c.properties.contains(.write) { props.append("write") }
            if c.properties.contains(.writeWithoutResponse) { props.append("writeNR") }
            if c.properties.contains(.notify) { props.append("notify") }
            if c.properties.contains(.indicate) { props.append("indicate") }
            addLog("  Característica \(c.uuid.uuidString) [\(props.joined(separator: ","))]")
            if c.properties.contains(.notify) || c.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: c)
            }
            let boschService = service.uuid == Self.glmService || service.uuid == Self.oldService
            let writable = c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse)
            if c.uuid == Self.glmChar || (boschService && writable) {
                let type: CBCharacteristicWriteType = c.properties.contains(.write) ? .withResponse : .withoutResponse
                peripheral.writeValue(Data(Self.autoSync), for: c, type: type)
                addLog("  → enviado auto-sync \(Self.hex(Data(Self.autoSync)))")
            }
        }
        state = .ready
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        addLog("← \(characteristic.uuid.uuidString.prefix(8)) \(Self.hex(data))")
        if let m = Self.decode(data) {
            lastMeasurement = m
            addLog("   MEDIDA: \(String(format: "%.4f", m)) m")
            DispatchQueue.main.async { self.onMeasurement?(m) }
        } else {
            let cands = Self.floatCandidates(data)
            if !cands.isEmpty { addLog("   candidatos float32: \(cands)") }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        addLog("   escrita \(error == nil ? "ok" : "falhou: \(error!.localizedDescription)")")
    }

    // MARK: - Descodificação

    static func hex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined(separator: " ") }

    private static func float32LE(_ b: [UInt8], _ o: Int) -> Float? {
        guard o + 4 <= b.count else { return nil }
        let bits = UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
        return Float(bitPattern: bits)
    }

    /// Protocolo Bosch: frame "C0 55 10 …" (em qualquer posição do pacote), distância em float32 LE 7 bytes depois.
    static func decode(_ d: Data) -> Double? {
        let b = [UInt8](d)
        guard b.count >= 11 else { return nil }
        for i in 0...(b.count - 11) where b[i] == 0xC0 && b[i + 1] == 0x55 && b[i + 2] == 0x10 {
            if let f = float32LE(b, i + 7), f.isFinite, f > 0.03, f < 100 { return Double(f) }
            return nil
        }
        return nil
    }

    /// Para diagnóstico: valores float32 plausíveis (0,03–100 m) em qualquer posição.
    static func floatCandidates(_ d: Data) -> String {
        let b = [UInt8](d)
        guard b.count >= 4 else { return "" }
        var out: [String] = []
        for o in 0...(b.count - 4) {
            if let f = float32LE(b, o), f.isFinite, f > 0.03, f < 100 { out.append("@\(o)=\(String(format: "%.4f", f))") }
        }
        return out.joined(separator: " ")
    }
}

/// Ecrã de teste do medidor: liga, mostra a última medida e todo o registo, e permite partilhá-lo.
final class LaserTestViewController: UIViewController {

    private let stateLabel = UILabel()
    private let valueLabel = UILabel()
    private let logView = UITextView()
    private let laser = BoschLaser.shared

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Medidor laser"
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Partilhar registo", style: .plain,
                                                            target: self, action: #selector(shareLog))

        stateLabel.font = .preferredFont(forTextStyle: .headline)
        stateLabel.numberOfLines = 0
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 44, weight: .bold)
        valueLabel.text = "— m"
        let help = UILabel()
        help.numberOfLines = 0
        help.font = .preferredFont(forTextStyle: .footnote)
        help.textColor = .secondaryLabel
        help.text = "Ligue o Bluetooth do Bosch, toque em Ligar e faça 3 medições de distâncias conhecidas (ex.: 1,000 m e 2,500 m). Depois toque em \"Partilhar registo\" e envie-o."

        var c1 = UIButton.Configuration.filled(); c1.title = "Ligar"; c1.cornerStyle = .large
        let connect = UIButton(configuration: c1, primaryAction: UIAction { [weak self] _ in self?.laser.connect() })
        var c2 = UIButton.Configuration.gray(); c2.title = "Desligar"; c2.cornerStyle = .large
        let disconnect = UIButton(configuration: c2, primaryAction: UIAction { [weak self] _ in self?.laser.disconnect() })
        let buttons = UIStackView(arrangedSubviews: [connect, disconnect])
        buttons.spacing = 12
        buttons.distribution = .fillEqually

        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.backgroundColor = .secondarySystemBackground
        logView.layer.cornerRadius = 8

        let stack = UIStackView(arrangedSubviews: [stateLabel, valueLabel, buttons, help, logView])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        laser.onChange = { [weak self] in self?.refresh() }
        laser.onMeasurement = { [weak self] m in
            self?.valueLabel.text = String(format: "%.3f m", m).replacingOccurrences(of: ".", with: ",")
        }
        refresh()
    }

    private func refresh() {
        stateLabel.text = "\(laser.state.rawValue)\(laser.deviceName.map { " · \($0)" } ?? "")"
        logView.text = laser.log.suffix(300).joined(separator: "\n")
        if !logView.text.isEmpty {
            logView.scrollRangeToVisible(NSRange(location: logView.text.count - 1, length: 1))
        }
    }

    @objc private func shareLog() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("registo_medidor_laser.txt")
        try? laser.logText().write(to: url, atomically: true, encoding: .utf8)
        let a = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        a.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(a, animated: true)
    }
}
