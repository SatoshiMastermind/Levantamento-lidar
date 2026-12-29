import Foundation
import ARKit
import CoreMotion
import simd

/// Deteta quando o iPhone perde a posição (saltos) para não estragar o que já foi medido.
struct VigiaPosicao {
    private(set) var perdido = false
    private var anterior: (p: SIMD3<Float>, t: TimeInterval)?
    private var ultimaBoa: SIMD3<Float>?
    private var estavelDesde: TimeInterval?
    private var atual = SIMD3<Float>(repeating: 0)

    mutating func atualizar(posicao p: SIMD3<Float>, t: TimeInterval, normal: Bool, relocalizar: Bool) {
        atual = p
        var salto = false
        if let a = anterior {
            let dt = Float(t - a.t)
            let limite: Float = dt > 1 ? 1.5 : 0.4 + 2.5 * max(0, dt)
            salto = simd_distance(a.p, p) > limite
        }
        anterior = (p, t)
        if ultimaBoa != nil && (salto || relocalizar) { perdido = true; estavelDesde = nil }
        if !normal || salto { estavelDesde = nil; return }
        if estavelDesde == nil { estavelDesde = t }
        if perdido {
            // só retoma quando está estável e de volta ao sítio onde estava
            if let b = ultimaBoa, t - (estavelDesde ?? t) > 2, simd_distance(b, p) < 1.5 { perdido = false }
        } else {
            ultimaBoa = p
        }
    }

    /// «Continuar daqui»: aceita a posição atual.
    mutating func aceitar() { perdido = false; ultimaBoa = atual }
}

/// Norte pela bússola, sem deixar que ela rode o mundo do ARKit (perto de metal salta).
final class Bussola {
    private let motion = CMMotionManager()
    private var soma = SIMD2<Float>(0, 0)

    init() {
        guard motion.isDeviceMotionAvailable,
              CMMotionManager.availableAttitudeReferenceFrames().contains(.xMagneticNorthZVertical) else { return }
        motion.deviceMotionUpdateInterval = 0.5
        motion.startDeviceMotionUpdates(using: .xMagneticNorthZVertical)
    }

    deinit { motion.stopDeviceMotionUpdates() }

    func amostrar(camara t: simd_float4x4) {
        guard let m = motion.deviceMotion?.attitude.rotationMatrix else { return }
        let f = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        // direção da câmara de trás no referencial magnético (X = norte, Y = oeste, Z = cima)
        let x = Float(-m.m31), y = Float(-m.m32)
        guard abs(f.y) < 0.7, x * x + y * y > 0.25 else { return }
        let azReal = atan2(-y, x)
        let azMundo = atan2(f.x, -f.z)
        let d = azReal - azMundo
        soma += SIMD2<Float>(cos(d), sin(d))
    }

    /// Direção do norte (x, z) no referencial do mundo.
    var norteMundo: SIMD2<Float>? {
        guard simd_length(soma) > 2 else { return nil }
        let d = atan2(soma.y, soma.x)
        return SIMD2<Float>(sin(-d), -cos(-d))
    }
}

/// Rascunho gravado durante a medição: permite recuperar se a app fechar.
extension LiDARSessionHandler {

    static let nomeRascunho = "rascunho.json"

    func gravarRascunho() {
        guard let pasta = photoFolder?.deletingLastPathComponent() else { return }
        let enc = JSONEncoder()
        func gravar<T: Encodable>(_ v: T, _ nome: String) {
            if let d = try? enc.encode(v) { try? d.write(to: pasta.appendingPathComponent(nome), options: .atomic) }
        }
        gravar(vaos, "vaos.json")
        gravar(marks, "medidas_bosch.json")
        gravar(divisoes, "divisoes.json")
        gravar(notas, "notas.json")
        var t: [String: [[Float]]] = [:]
        for (id, m) in transformacoes { t[id.uuidString] = [m.columns.0, m.columns.1, m.columns.2, m.columns.3].map { [$0.x, $0.y, $0.z, $0.w] } }
        var r: [String: Any] = ["ancoras": cloud.indiceRascunho(), "fotos": cloud.fotosRascunho, "transformacoes": t]
        if let n = cloud.norteMundo { r["norte"] = [n.x, n.y] }
        if JSONSerialization.isValidJSONObject(r), let d = try? JSONSerialization.data(withJSONObject: r) {
            try? d.write(to: pasta.appendingPathComponent(Self.nomeRascunho), options: .atomic)
        }
    }

    /// Reconstrói um levantamento interrompido a partir da pasta.
    static func recuperar(_ pasta: URL) -> (LiDARSessionHandler, [UUID: simd_float4x4])? {
        guard let d = try? Data(contentsOf: pasta.appendingPathComponent(nomeRascunho)),
              let r = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let indice = r["ancoras"] as? [[String: Any]], !indice.isEmpty else { return nil }
        let fotos = pasta.appendingPathComponent("fotos", isDirectory: true)
        let cloud = AnchoredCloud(photoFolder: fotos)
        cloud.restaurar(indice: indice, fotos: r["fotos"] as? [[String: Any]] ?? [], ficheiro: pasta.appendingPathComponent("ancoras.bin"))
        if let n = r["norte"] as? [Double], n.count == 2 { cloud.norteMundo = SIMD2<Float>(Float(n[0]), Float(n[1])) }
        let h = LiDARSessionHandler(cloud: cloud)
        h.photoFolder = fotos
        let dec = JSONDecoder()
        func ler<T: Decodable>(_ nome: String, _ tipo: T.Type) -> T? {
            (try? Data(contentsOf: pasta.appendingPathComponent(nome))).flatMap { try? dec.decode(T.self, from: $0) }
        }
        h.restaurar(vaos: ler("vaos.json", [VaoMark].self) ?? [], marks: ler("medidas_bosch.json", [LaserMark].self) ?? [],
                    divisoes: ler("divisoes.json", [Divisao].self) ?? [], notas: ler("notas.json", [Nota].self) ?? [])
        var t: [UUID: simd_float4x4] = [:]
        for (s, v) in r["transformacoes"] as? [String: [[Double]]] ?? [:] {
            guard let id = UUID(uuidString: s), v.count == 4 else { continue }
            func c(_ i: Int) -> SIMD4<Float> { SIMD4<Float>(Float(v[i][0]), Float(v[i][1]), Float(v[i][2]), Float(v[i][3])) }
            t[id] = simd_float4x4(c(0), c(1), c(2), c(3))
        }
        return (h, t)
    }
}
