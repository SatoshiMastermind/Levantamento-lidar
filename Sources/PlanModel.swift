import Foundation
import RoomPlan
import simd

// MARK: - Modelo 2D da planta (em metros, eixo Y para "norte" da planta)

struct PlanWall: Codable {
    var id: String          // P1, P2…
    var a: [Double]
    var b: [Double]
    var comprimento: Double
    var altura: Double
    var divisao: Int        // índice da divisão mais próxima (1…n), 0 se desconhecida
}

struct PlanOpening: Codable {
    var id: String          // PT1 / J1 / A1
    var tipo: String        // porta / janela / abertura
    var a: [Double]
    var b: [Double]
    var largura: Double
    var altura: Double
    var peitoril: Double    // altura da base acima do pavimento
    var aberta: Bool?
    /// Portas: extremo das dobradiças ("a" ou "b") e lado para onde abre
    /// (+1 = lado da normal (-dy, dx) do segmento a→b, -1 = lado oposto). nil = estimativa automática.
    var dobradica: String? = nil
    var lado: Int? = nil
    /// Portas: "simples" (1 folha), "dupla" (2 folhas), "correr" ou "sacada" (porta-janela de 2 folhas).
    /// Na de correr, `dobradica` indica para que extremo desliza.
    var subtipo: String? = nil
}

/// Medida mestra tirada com o medidor laser numa parede.
struct MasterMeasure: Codable {
    var parede: String
    var scan: Double
    var laser: Double
    var origem: String      // "manual" ou "bluetooth"
    var diferencaCm: Double { (scan - laser) * 100 }
}

struct PlanObject: Codable {
    var tipo: String
    var cantos: [[Double]]
    var altura: Double
}

struct PlanRoom: Codable {
    var nome: String
    var centro: [Double]
    var area: Double
    var peDireito: Double
}

struct PlanModel: Codable {
    var unidades = "metros"
    var origem = "RoomPlan (Apple) — sessão AR contínua"
    var rotacaoGraus: Double
    var paredes: [PlanWall]
    var portas: [PlanOpening]
    var janelas: [PlanOpening]
    var aberturas: [PlanOpening]
    var objetos: [PlanObject]
    var divisoes: [PlanRoom]
    var medidasMestras: [MasterMeasure] = []
}

// MARK: - Construção a partir do RoomPlan

enum PlanBuilder {

    static func build(walls: [CapturedRoom.Surface],
                      doors: [CapturedRoom.Surface],
                      windows: [CapturedRoom.Surface],
                      openings: [CapturedRoom.Surface],
                      objects: [CapturedRoom.Object],
                      rooms: [CapturedRoom]) -> PlanModel {

        // 1) Nível do pavimento = base mais baixa das paredes.
        let floorY: Double = walls.map { Double($0.transform.columns.3.y) - Double($0.dimensions.y) / 2 }.min() ?? 0

        // 2) Orientação dominante: alinhar a planta com as paredes (ângulos múltiplos de 90°).
        var sx = 0.0, sy = 0.0
        for w in walls {
            let (p, q) = rawSegment(w)
            let d = q - p
            let len = simd_length(d)
            guard len > 0.05 else { continue }
            let ang = atan2(d.y, d.x)
            sx += len * cos(4 * ang)
            sy += len * sin(4 * ang)
        }
        let phi = (sx == 0 && sy == 0) ? 0 : atan2(sy, sx) / 4
        let c = cos(-phi), s = sin(-phi)
        func rot(_ p: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(p.x * c - p.y * s, p.x * s + p.y * c)
        }

        // 3) Deslocar para que o canto inferior esquerdo fique em (0,0).
        var minX = Double.greatestFiniteMagnitude, minY = Double.greatestFiniteMagnitude
        for w in walls {
            let (p, q) = rawSegment(w)
            for r in [rot(p), rot(q)] { minX = min(minX, r.x); minY = min(minY, r.y) }
        }
        if minX == .greatestFiniteMagnitude { minX = 0; minY = 0 }
        let offset = SIMD2(minX, minY)
        func tr(_ p: SIMD2<Double>) -> SIMD2<Double> { rot(p) - offset }
        func trWorld(_ v: SIMD3<Float>) -> SIMD2<Double> { tr(SIMD2(Double(v.x), -Double(v.z))) }

        // 4) Divisões
        var planRooms: [PlanRoom] = []
        for (i, room) in rooms.enumerated() {
            let center: SIMD2<Double>
            var area = 0.0
            if let floor = room.floors.first {
                center = trWorld(translation(floor.transform))
                area = polygonArea(floor.polygonCorners)
                if area <= 0 { area = Double(floor.dimensions.x * floor.dimensions.y) }
            } else {
                let mids = room.walls.map { w -> SIMD2<Double> in
                    let (p, q) = rawSegment(w); return tr((p + q) / 2)
                }
                center = mids.isEmpty ? .zero : mids.reduce(.zero, +) / Double(mids.count)
            }
            let heights = room.walls.map { Double($0.dimensions.y) }
            let h = heights.isEmpty ? 0 : heights.reduce(0, +) / Double(heights.count)
            planRooms.append(PlanRoom(nome: "DIV. \(i + 1)", centro: [center.x, center.y], area: area, peDireito: h))
        }
        let centers = planRooms.map { SIMD2($0.centro[0], $0.centro[1]) }
        func nearestRoom(_ p: SIMD2<Double>) -> Int {
            guard !centers.isEmpty else { return 0 }
            var best = 0; var bd = Double.greatestFiniteMagnitude
            for (i, c) in centers.enumerated() {
                let d = simd_length(c - p); if d < bd { bd = d; best = i }
            }
            return best + 1
        }

        // 5) Paredes
        var planWalls: [PlanWall] = []
        for (i, w) in walls.enumerated() {
            let (p, q) = rawSegment(w)
            let a = tr(p), b = tr(q)
            planWalls.append(PlanWall(id: "P\(i + 1)", a: [a.x, a.y], b: [b.x, b.y],
                                      comprimento: simd_length(b - a),
                                      altura: Double(w.dimensions.y),
                                      divisao: nearestRoom((a + b) / 2)))
        }

        // 6) Vãos
        func opening(_ s: CapturedRoom.Surface, tipo: String, id: String) -> PlanOpening {
            let (p, q) = rawSegment(s)
            let a = tr(p), b = tr(q)
            let base = Double(s.transform.columns.3.y) - Double(s.dimensions.y) / 2 - floorY
            var isOpen: Bool? = nil
            if case .door(isOpen: let o) = s.category { isOpen = o }
            return PlanOpening(id: id, tipo: tipo, a: [a.x, a.y], b: [b.x, b.y],
                               largura: Double(s.dimensions.x), altura: Double(s.dimensions.y),
                               peitoril: max(0, base), aberta: isOpen, dobradica: nil, lado: nil)
        }
        let planDoors = doors.enumerated().map { opening($1, tipo: "porta", id: "PT\($0 + 1)") }
        let planWindows = windows.enumerated().map { opening($1, tipo: "janela", id: "J\($0 + 1)") }
        let planOpenings = openings.enumerated().map { opening($1, tipo: "abertura", id: "A\($0 + 1)") }

        // 7) Mobiliário / equipamento
        let planObjects: [PlanObject] = objects.map { o in
            let t = o.transform
            let ctr = translation(t)
            let ax = simd_normalize(SIMD3<Float>(t.columns.0.x, t.columns.0.y, t.columns.0.z)) * (o.dimensions.x / 2)
            let az = simd_normalize(SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)) * (o.dimensions.z / 2)
            let corners = [ctr - ax - az, ctr + ax - az, ctr + ax + az, ctr - ax + az].map { trWorld($0) }
            return PlanObject(tipo: objectName(o.category), cantos: corners.map { [$0.x, $0.y] }, altura: Double(o.dimensions.y))
        }

        return PlanModel(rotacaoGraus: -phi * 180 / .pi,
                         paredes: planWalls, portas: planDoors, janelas: planWindows,
                         aberturas: planOpenings, objetos: planObjects, divisoes: planRooms)
    }

    // MARK: Auxiliares

    static func translation(_ t: simd_float4x4) -> SIMD3<Float> {
        SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
    }

    /// Extremos do segmento em planta (x, -z), antes de rodar/deslocar.
    static func rawSegment(_ s: CapturedRoom.Surface) -> (SIMD2<Double>, SIMD2<Double>) {
        let t = s.transform
        let c = translation(t)
        let ax = simd_normalize(SIMD3<Float>(t.columns.0.x, t.columns.0.y, t.columns.0.z))
        let half = s.dimensions.x / 2
        let p = c - ax * half, q = c + ax * half
        return (SIMD2(Double(p.x), -Double(p.z)), SIMD2(Double(q.x), -Double(q.z)))
    }

    /// Área de um polígono plano em 3D (independente do plano em que está).
    static func polygonArea(_ pts: [SIMD3<Float>]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var acc = SIMD3<Double>(0, 0, 0)
        for i in 0..<pts.count {
            let a = SIMD3<Double>(Double(pts[i].x), Double(pts[i].y), Double(pts[i].z))
            let j = (i + 1) % pts.count
            let b = SIMD3<Double>(Double(pts[j].x), Double(pts[j].y), Double(pts[j].z))
            acc += simd_cross(a, b)
        }
        return simd_length(acc) / 2
    }

    static func objectName(_ c: CapturedRoom.Object.Category) -> String {
        switch c {
        case .storage: return "Armario"
        case .refrigerator: return "Frigorifico"
        case .stove: return "Fogao"
        case .bed: return "Cama"
        case .sink: return "Lava"
        case .washerDryer: return "Maq.Roupa"
        case .toilet: return "Sanita"
        case .bathtub: return "Banheira"
        case .oven: return "Forno"
        case .dishwasher: return "Maq.Loica"
        case .table: return "Mesa"
        case .sofa: return "Sofa"
        case .chair: return "Cadeira"
        case .fireplace: return "Lareira"
        case .television: return "TV"
        case .stairs: return "Escada"
        @unknown default: return "Objeto"
        }
    }
}
