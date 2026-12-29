import Foundation
import ARKit
import CoreImage
import ImageIO
import simd

/// Nuvem de pontos LiDAR "ancorada".
///
/// Em vez de fixar cada ponto logo nas coordenadas do mundo (o que congela a deriva do seguimento),
/// os pontos são guardados em coordenadas LOCAIS de keyframes. Cada keyframe é um ARAnchor que o
/// ARKit vai corrigindo quando reconhece zonas por onde já passou (fecho de volta). No fim, cada
/// keyframe é reposicionado com a transformação corrigida da sua âncora e só então tudo é fundido.
final class AnchoredCloud {

    struct Voxel {
        var sx: Float = 0, sy: Float = 0, sz: Float = 0
        var r: Float = 0, g: Float = 0, b: Float = 0
        var n: UInt32 = 0
    }

    final class Keyframe {
        let id: UUID
        let initial: simd_float4x4
        let created: TimeInterval
        var voxels: [Int64: Voxel] = [:]
        /// Depois de gravada em disco (ancoras.bin) a memória é libertada.
        var emDisco = false
        var offset = 0          // registos antes deste no ficheiro
        var total = 0           // registos gravados
        var troco = 0           // muda quando se continua depois de perder a posição
        init(id: UUID, initial: simd_float4x4, created: TimeInterval) {
            self.id = id; self.initial = initial; self.created = created
        }
    }

    struct Stats {
        var points = 0
        var frames = 0
        var keyframes = 0
        var photos = 0
        var goodDepthRatio: Float = 1     // fração de pixels com confiança alta no último frame
        var speed: Float = 0              // m/s
        var revisiting = false            // a câmara está a repassar uma zona já gravada
        var skippedFrames = 0             // leituras não gravadas por serem repassagens
    }

    // Parâmetros
    let localVoxel: Float
    let outputVoxel: Float
    /// Pontos já no referencial CAD (para o visualizador 3D), libertados depois de usados.
    var lastCAD: ([SIMD3<Float>], [SIMD3<UInt16>])?
    let pixelStride: Int
    let minDepth: Float = 0.5      // muito perto o LiDAR puxa as paredes para a frente
    let maxDepth: Float = 3.5      // muito longe perde precisão
    /// Calibração: o LiDAR do iPhone coloca cada superfície ~1,7 cm à frente (validado com o Bosch:
    /// comprimentos, larguras e pé-direito saíam 2,5–4 cm curtos). Somado a cada leitura de profundidade.
    let depthBias: Float = 0.017
    let keyframeDistance: Float = 0.5
    let keyframeAngle: Float = 20
    /// Repassagens: uma zona vista há mais de `revisitAge` segundos, de uma posição a menos de
    /// `revisitDistance` e com direção semelhante, não é gravada outra vez (evita paredes duplicadas).
    let revisitAge: TimeInterval = 15
    let revisitDistance: Float = 0.6
    let revisitAngle: Float = 30

    /// Chamado (na fila de processamento) quando é preciso acrescentar uma âncora à sessão.
    var requestAnchor: ((ARAnchor) -> Void)?

    private(set) var keyframes: [Keyframe] = []
    private var current: Keyframe?
    var currentKeyframeId: UUID? { current?.id }
    /// Ficheiro onde as âncoras já fechadas são gravadas durante a medição (nil = tudo em memória).
    var ficheiroAncoras: URL?
    private var escrita: FileHandle?
    private var registosEmDisco = 0
    private var troco = 0
    /// Intervalo mínimo entre leituras; aumenta quando o iPhone aquece.
    var intervalo: TimeInterval = 0.2
    /// Cópia leve (10 cm) para o mapa e para verificar pontos, sem percorrer a nuvem toda.
    private var leve: [Int64: SIMD3<Float>] = [:]
    private(set) var celulasMapa: Set<SIMD2<Int32>> = []
    private(set) var percurso: [SIMD2<Float>] = []
    /// Direção do norte no referencial do mundo (x, z), medida pela bússola sem rodar o mundo.
    var norteMundo: SIMD2<Float>?
    private(set) var stats = Stats()
    private(set) var photos: [[String: Any]] = []

    private var lastTransform: simd_float4x4?
    private var lastTimestamp: TimeInterval = 0
    private var lastPhotoTransform: simd_float4x4?
    private let photoFolder: URL?
    private let ciContext = CIContext()

    init(localVoxel: Float = 0.025, outputVoxel: Float = 0.02, pixelStride: Int = 2, photoFolder: URL?) {
        self.localVoxel = localVoxel
        self.outputVoxel = outputVoxel
        self.pixelStride = pixelStride
        self.photoFolder = photoFolder
    }

    // MARK: - Auxiliares

    static func position(_ t: simd_float4x4) -> SIMD3<Float> { SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z) }

    private static func moved(_ a: simd_float4x4, _ b: simd_float4x4, dist: Float, angleDeg: Float) -> Bool {
        if simd_length(position(a) - position(b)) > dist { return true }
        let fa = -SIMD3<Float>(a.columns.2.x, a.columns.2.y, a.columns.2.z)
        let fb = -SIMD3<Float>(b.columns.2.x, b.columns.2.y, b.columns.2.z)
        return simd_dot(simd_normalize(fa), simd_normalize(fb)) < cos(angleDeg * .pi / 180)
    }

    private static func key(_ p: SIMD3<Float>, _ size: Float) -> Int64 {
        let ix = Int64((p.x / size).rounded(.down)) + (1 << 20)
        let iy = Int64((p.y / size).rounded(.down)) + (1 << 20)
        let iz = Int64((p.z / size).rounded(.down)) + (1 << 20)
        return (ix << 42) | (iy << 21) | iz
    }

    private func isRevisit(_ camT: simd_float4x4, now: TimeInterval) -> Bool {
        let p = Self.position(camT)
        let f = simd_normalize(-SIMD3<Float>(camT.columns.2.x, camT.columns.2.y, camT.columns.2.z))
        let cosMax = cos(revisitAngle * .pi / 180)
        for kf in keyframes where now - kf.created > revisitAge && kf !== current {
            guard simd_length(Self.position(kf.initial) - p) < revisitDistance else { continue }
            let g = simd_normalize(-SIMD3<Float>(kf.initial.columns.2.x, kf.initial.columns.2.y, kf.initial.columns.2.z))
            if simd_dot(f, g) > cosMax { return true }
        }
        return false
    }

    // MARK: - Integração de um frame (chamar sempre na mesma fila)

    func process(_ frame: ARFrame) {
        guard case .normal = frame.camera.trackingState else { return }
        if frame.timestamp - lastTimestamp < intervalo { return }
        let camT = frame.camera.transform
        if let last = lastTransform {
            let dt = Float(frame.timestamp - lastTimestamp)
            if dt > 0 { stats.speed = simd_length(Self.position(camT) - Self.position(last)) / dt }
            if !Self.moved(last, camT, dist: 0.03, angleDeg: 3) { return }
        }
        lastTransform = camT
        lastTimestamp = frame.timestamp

        if isRevisit(camT, now: frame.timestamp) {
            stats.revisiting = true
            stats.skippedFrames += 1
            return
        }
        stats.revisiting = false

        guard let depthData = frame.sceneDepth, let confMap = depthData.confidenceMap else { return }

        // Keyframe novo?
        if current == nil || Self.moved(current!.initial, camT, dist: keyframeDistance, angleDeg: keyframeAngle) {
            let anchor = ARAnchor(name: "kf", transform: camT)
            let kf = Keyframe(id: anchor.identifier, initial: camT, created: frame.timestamp)
            kf.troco = troco
            gravarEmDisco(current)
            keyframes.append(kf)
            current = kf
            stats.keyframes = keyframes.count
            requestAnchor?(anchor)
        }
        guard let kf = current else { return }

        // Transformação ATUAL da âncora (já com as correções que o ARKit tenha feito até agora)
        var anchorT = kf.initial
        for a in frame.anchors where a.identifier == kf.id { anchorT = a.transform; break }
        let toLocal = anchorT.inverse

        let depthMap = depthData.depthMap
        let image = frame.capturedImage
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        CVPixelBufferLockBaseAddress(confMap, .readOnly)
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
            CVPixelBufferUnlockBaseAddress(confMap, .readOnly)
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
        }

        let dw = CVPixelBufferGetWidth(depthMap), dh = CVPixelBufferGetHeight(depthMap)
        let iw = CVPixelBufferGetWidth(image), ih = CVPixelBufferGetHeight(image)
        guard let dBase = CVPixelBufferGetBaseAddress(depthMap),
              let cBase = CVPixelBufferGetBaseAddress(confMap),
              CVPixelBufferGetPlaneCount(image) >= 2,
              let yBase = CVPixelBufferGetBaseAddressOfPlane(image, 0),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return }
        let dRow = CVPixelBufferGetBytesPerRow(depthMap)
        let cRow = CVPixelBufferGetBytesPerRow(confMap)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let uvRow = CVPixelBufferGetBytesPerRowOfPlane(image, 1)

        let K = frame.camera.intrinsics
        let sxK = Float(dw) / Float(iw), syK = Float(dh) / Float(ih)
        let fx = K[0][0] * sxK, fy = K[1][1] * syK
        let cx = K[2][0] * sxK, cy = K[2][1] * syK
        let imgScaleX = Float(iw) / Float(dw), imgScaleY = Float(ih) / Float(dh)
        let camToLocal = toLocal * camT

        var total = 0, good = 0
        var v = 0
        while v < dh {
            let dRowPtr = dBase.advanced(by: v * dRow).assumingMemoryBound(to: Float32.self)
            let cRowPtr = cBase.advanced(by: v * cRow).assumingMemoryBound(to: UInt8.self)
            var u = 0
            while u < dw {
                total += 1
                let d = dRowPtr[u]
                if cRowPtr[u] >= 2 && d >= minDepth && d <= maxDepth {
                    good += 1
                    let dc = d + depthBias
                    let xc = (Float(u) - cx) * dc / fx
                    let yc = -(Float(v) - cy) * dc / fy
                    let l4 = camToLocal * SIMD4<Float>(xc, yc, -dc, 1)
                    let p = SIMD3<Float>(l4.x, l4.y, l4.z)

                    let px = min(Int(Float(u) * imgScaleX), iw - 1)
                    let py = min(Int(Float(v) * imgScaleY), ih - 1)
                    let Y = Float(yBase.advanced(by: py * yRow + px).assumingMemoryBound(to: UInt8.self).pointee)
                    let uvPtr = uvBase.advanced(by: (py / 2) * uvRow + (px / 2) * 2).assumingMemoryBound(to: UInt8.self)
                    let Cb = Float(uvPtr[0]) - 128, Cr = Float(uvPtr[1]) - 128

                    let k = Self.key(p, localVoxel)
                    var vx = kf.voxels[k] ?? Voxel()
                    vx.sx += p.x; vx.sy += p.y; vx.sz += p.z
                    vx.r += Y + 1.402 * Cr
                    vx.g += Y - 0.344136 * Cb - 0.714136 * Cr
                    vx.b += Y + 1.772 * Cb
                    vx.n += 1
                    kf.voxels[k] = vx
                    if good % 4 == 0 {
                        let w4 = camT * SIMD4<Float>(xc, yc, -dc, 1)
                        juntarLeve(SIMD3<Float>(w4.x, w4.y, w4.z), alturaCamara: camT.columns.3.y)
                    }
                }
                u += pixelStride
            }
            v += pixelStride
        }
        stats.frames += 1
        stats.goodDepthRatio = total > 0 ? Float(good) / Float(total) : 0
        if stats.frames % 10 == 0 {
            stats.points = keyframes.reduce(0) { $0 + ($1.emDisco ? $1.total : $1.voxels.count) }
            let c = SIMD2<Float>(camT.columns.3.x, camT.columns.3.z)
            if percurso.last.map({ simd_distance($0, c) > 0.25 }) ?? true { percurso.append(c) }
        }

        if photoFolder != nil,
           lastPhotoTransform == nil || Self.moved(lastPhotoTransform!, camT, dist: 0.8, angleDeg: 25) {
            lastPhotoTransform = camT
            savePhoto(image: image, camera: frame.camera, timestamp: frame.timestamp, keyframe: kf.id)
        }
    }

    private func savePhoto(image: CVPixelBuffer, camera: ARCamera, timestamp: TimeInterval, keyframe: UUID) {
        guard let folder = photoFolder else { return }
        let name = String(format: "foto_%04d.jpg", photos.count + 1)
        let ci = CIImage(cvPixelBuffer: image)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let data = ciContext.jpegRepresentation(of: ci, colorSpace: cs,
                                                      options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.85])
        else { return }
        try? data.write(to: folder.appendingPathComponent(name))
        let t = camera.transform
        let K = camera.intrinsics
        photos.append([
            "ficheiro": name,
            "timestamp": timestamp,
            "keyframe": keyframe.uuidString,
            "resolucao": [CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image)],
            "pose_colunas": [t.columns.0, t.columns.1, t.columns.2, t.columns.3].map { [$0.x, $0.y, $0.z, $0.w] },
            "intrinsecos": ["fx": K[0][0], "fy": K[1][1], "cx": K[2][0], "cy": K[2][1]]
        ])
        stats.photos = photos.count
    }

    // MARK: - Gravação durante a medição

    private func juntarLeve(_ p: SIMD3<Float>, alturaCamara: Float) {
        let k = Self.key(p, 0.1)
        if leve[k] != nil { return }
        leve[k] = p
        let h = p.y - alturaCamara
        if h > -1.1 && h < 0.5 { celulasMapa.insert(SIMD2<Int32>(Int32((p.x / 0.1).rounded(.down)), Int32((p.z / 0.1).rounded(.down)))) }
    }

    func pontosLeves() -> [SIMD3<Float>] { Array(leve.values) }

    /// Continuar depois de perder a posição: o que vem a seguir fica marcado como outro troço.
    func novoTroco() { gravarEmDisco(current); current = nil; troco += 1; lastTransform = nil }

    /// Fecha a âncora atual (usado quando a posição se perde).
    func fecharAncora() { gravarEmDisco(current); current = nil }

    private func registos(_ voxels: [Int64: Voxel]) -> Data {
        var buf = Data()
        buf.reserveCapacity(voxels.count * 19)
        for (_, v) in voxels {
            let n = Float(v.n)
            var x = v.sx / n, y = v.sy / n, z = v.sz / n
            withUnsafeBytes(of: &x) { buf.append(contentsOf: $0) }
            withUnsafeBytes(of: &y) { buf.append(contentsOf: $0) }
            withUnsafeBytes(of: &z) { buf.append(contentsOf: $0) }
            buf.append(UInt8(max(0, min(255, (v.r / n).rounded()))))
            buf.append(UInt8(max(0, min(255, (v.g / n).rounded()))))
            buf.append(UInt8(max(0, min(255, (v.b / n).rounded()))))
            var cnt = v.n.littleEndian
            withUnsafeBytes(of: &cnt) { buf.append(contentsOf: $0) }
        }
        return buf
    }

    private func gravarEmDisco(_ kf: Keyframe?) {
        guard let kf, !kf.emDisco, !kf.voxels.isEmpty, let url = ficheiroAncoras else { return }
        if escrita == nil {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            escrita = try? FileHandle(forWritingTo: url)
        }
        guard let h = escrita else { return }
        do { try h.write(contentsOf: registos(kf.voxels)) } catch {
            // sem espaço: mantém em memória e repõe o fim do ficheiro
            try? h.truncate(atOffset: UInt64(registosEmDisco * 19))
            return
        }
        kf.offset = registosEmDisco
        kf.total = kf.voxels.count
        kf.emDisco = true
        registosEmDisco += kf.total
        kf.voxels = [:]
    }

    /// Índice das âncoras para o rascunho. A âncora ainda aberta é fechada se tiver mais de `maxIdade` s.
    func indiceRascunho() -> [[String: Any]] {
        keyframes.filter { $0.emDisco }.map { kf in
            ["id": kf.id.uuidString, "inicial": [kf.initial.columns.0, kf.initial.columns.1, kf.initial.columns.2, kf.initial.columns.3].map { [$0.x, $0.y, $0.z, $0.w] },
             "offset": kf.offset, "pontos": kf.total, "troco": kf.troco]
        }
    }

    var fotosRascunho: [[String: Any]] { photos }

    /// Reconstrói a nuvem a partir de um rascunho (levantamento interrompido).
    func restaurar(indice: [[String: Any]], fotos: [[String: Any]], ficheiro: URL) {
        ficheiroAncoras = ficheiro
        for e in indice {
            guard let s = e["id"] as? String, let id = UUID(uuidString: s),
                  let m = e["inicial"] as? [[Double]], m.count == 4,
                  let offset = e["offset"] as? Int, let total = e["pontos"] as? Int else { continue }
            func c(_ i: Int) -> SIMD4<Float> { SIMD4<Float>(Float(m[i][0]), Float(m[i][1]), Float(m[i][2]), Float(m[i][3])) }
            let kf = Keyframe(id: id, initial: simd_float4x4(c(0), c(1), c(2), c(3)), created: 0)
            kf.emDisco = true; kf.offset = offset; kf.total = total; kf.troco = e["troco"] as? Int ?? 0
            keyframes.append(kf)
        }
        photos = fotos
        stats.keyframes = keyframes.count
        stats.photos = fotos.count
        stats.points = keyframes.reduce(0) { $0 + $1.total }
    }

    // MARK: - Fusão final com as âncoras corrigidas

    struct DriftReport: Codable {
        var keyframes: Int
        var correcaoMediaCm: Double
        var correcaoMaximaCm: Double
        var ancorasEncontradas: Int
    }

    /// Reposiciona cada keyframe com a transformação final da sua âncora e funde tudo numa grelha global.
    /// Grava o PLY e devolve o relatório de deriva corrigida.
    func finalize(anchors: [ARAnchor], writePLYTo url: URL, keyframesTo kfFolder: URL? = nil) throws -> DriftReport {
        var finalT: [UUID: simd_float4x4] = [:]
        for a in anchors { finalT[a.identifier] = a.transform }
        return try finalize(transforms: finalT, writePLYTo: url, keyframesTo: kfFolder)
    }

    func finalize(transforms finalT: [UUID: simd_float4x4], writePLYTo url: URL, keyframesTo kfFolder: URL? = nil) throws -> DriftReport {
        for kf in keyframes { gravarEmDisco(kf) }
        try? escrita?.close(); escrita = nil
        leve = [:]; celulasMapa = []

        // Pontos de cada âncora em separado (coordenadas locais + poses), para correção de deriva fora do iPhone.
        var kfHandle: FileHandle? = nil
        var kfIndex: [[String: Any]] = []
        var kfOffset = 0
        if ficheiroAncoras == nil, let kfFolder {
            let bin = kfFolder.appendingPathComponent("ancoras.bin")
            FileManager.default.createFile(atPath: bin.path, contents: nil)
            kfHandle = try? FileHandle(forWritingTo: bin)
        }
        let leitura = ficheiroAncoras.flatMap { try? FileHandle(forReadingFrom: $0) }
        defer { try? kfHandle?.close(); try? leitura?.close() }
        func cols(_ t: simd_float4x4) -> [[Float]] { [t.columns.0, t.columns.1, t.columns.2, t.columns.3].map { [$0.x, $0.y, $0.z, $0.w] } }

        var global: [Int64: Voxel] = [:]
        var corrections: [Double] = []
        var found = 0
        for kf in keyframes {
            let T1: simd_float4x4
            if let t = finalT[kf.id] { T1 = t; found += 1 } else { T1 = kf.initial }
            corrections.append(Double(simd_length(Self.position(T1) - Self.position(kf.initial))) * 100)
            func juntar(_ x: Float, _ y: Float, _ z: Float, _ r: Float, _ g0: Float, _ b: Float, _ cnt: UInt32) {
                let n = Float(cnt)
                let w4 = T1 * SIMD4<Float>(x, y, z, 1)
                let p = SIMD3<Float>(w4.x, w4.y, w4.z)
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return }
                let k = Self.key(p, outputVoxel)
                var g = global[k] ?? Voxel()
                g.sx += p.x * n; g.sy += p.y * n; g.sz += p.z * n
                g.r += r * n; g.g += g0 * n; g.b += b * n
                g.n += cnt
                global[k] = g
            }
            var quantos = kf.voxels.count
            if kf.emDisco {
                quantos = 0
                autoreleasepool {
                    guard let leitura, (try? leitura.seek(toOffset: UInt64(kf.offset * 19))) != nil,
                          let data = try? leitura.read(upToCount: kf.total * 19) else { return }
                    quantos = data.count / 19
                    data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                        for i in 0..<quantos {
                            let o = i * 19
                            juntar(b.loadUnaligned(fromByteOffset: o, as: Float.self),
                                   b.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                                   b.loadUnaligned(fromByteOffset: o + 8, as: Float.self),
                                   Float(b[o + 12]), Float(b[o + 13]), Float(b[o + 14]),
                                   max(1, UInt32(littleEndian: b.loadUnaligned(fromByteOffset: o + 15, as: UInt32.self))))
                        }
                    }
                }
            } else {
                kfHandle?.write(registos(kf.voxels))
                for (_, v) in kf.voxels {
                    let n = Float(v.n)
                    juntar(v.sx / n, v.sy / n, v.sz / n, v.r / n, v.g / n, v.b / n, v.n)
                }
                kf.voxels = [:]
            }
            kfIndex.append(["id": kf.id.uuidString, "inicial": cols(kf.initial), "final": cols(T1),
                            "offset": kf.emDisco ? kf.offset : kfOffset, "pontos": quantos, "troco": kf.troco])
            kfOffset += quantos
        }
        if let kfFolder {
            let meta: [String: Any] = ["formato": "registo de 19 bytes: x,y,z float32 LE (locais da ancora), r,g,b uint8, leituras uint32 LE",
                                       "voxel_local_m": localVoxel, "ancoras": kfIndex]
            if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted]) {
                try? data.write(to: kfFolder.appendingPathComponent("ancoras.json"))
            }
        }
        try Self.writePLY(global, voxelSize: outputVoxel, to: url)
        lastCAD = try? Self.writeLAS(global, to: url.deletingLastPathComponent().appendingPathComponent("nuvem_CAD.las"), norteMundo: norteMundo)
        stats.points = global.count
        let mean = corrections.isEmpty ? 0 : corrections.reduce(0, +) / Double(corrections.count)
        return DriftReport(keyframes: keyframes.count, correcaoMediaCm: (mean * 10).rounded() / 10,
                           correcaoMaximaCm: ((corrections.max() ?? 0) * 10).rounded() / 10,
                           ancorasEncontradas: found)
    }

    /// PLY binário: x,y,z (float), r,g,b (uchar), n.º de leituras (uint). Metros, Y vertical.
    static func writePLY(_ voxels: [Int64: Voxel], voxelSize: Float, to url: URL) throws {
        var header = "ply\nformat binary_little_endian 1.0\n"
        header += "comment Nuvem LiDAR iPhone (ancorada, deriva corrigida) - metros, Y para cima - media por voxel de \(voxelSize) m\n"
        header += "element vertex \(voxels.count)\n"
        header += "property float x\nproperty float y\nproperty float z\n"
        header += "property uchar red\nproperty uchar green\nproperty uchar blue\n"
        header += "property uint leituras\nend_header\n"
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        handle.write(header.data(using: .ascii)!)
        var buf = Data()
        buf.reserveCapacity(1 << 20)
        func clamp(_ x: Float) -> UInt8 { UInt8(max(0, min(255, x.rounded()))) }
        for (_, v) in voxels {
            let n = Float(v.n)
            var x = v.sx / n, y = v.sy / n, z = v.sz / n
            withUnsafeBytes(of: &x) { buf.append(contentsOf: $0) }
            withUnsafeBytes(of: &y) { buf.append(contentsOf: $0) }
            withUnsafeBytes(of: &z) { buf.append(contentsOf: $0) }
            buf.append(clamp(v.r / n)); buf.append(clamp(v.g / n)); buf.append(clamp(v.b / n))
            var cnt = v.n.littleEndian
            withUnsafeBytes(of: &cnt) { buf.append(contentsOf: $0) }
            if buf.count > (1 << 20) { handle.write(buf); buf.removeAll(keepingCapacity: true) }
        }
        if !buf.isEmpty { handle.write(buf) }
    }

    /// Nuvem para CAD (ZWCAD/AutoCAD): LAS 1.2 formato 2 (XYZ + RGB), metros, Z para cima,
    /// chão em Z = 0 e paredes dominantes alinhadas com os eixos X/Y (planta não espelhada).
    /// Transformação usada no último nuvem_CAD.las (para pôr a malha nas mesmas coordenadas).
    static var lastXform: (c: Float, s: Float, floor: Float, offX: Double, offY: Double)?

    /// Malha ARKit em binário para o visualizador (mesmas coordenadas do LAS).
    static func meshForViewer(_ anchors: [ARMeshAnchor]) -> String {
        guard let x = lastXform, !anchors.isEmpty else { return "" }
        var V: [SIMD3<Float>] = []; var C: [UInt8] = []
        var Fm: [UInt32] = [], Ft: [UInt32] = []
        for a in anchors {
            let g = a.geometry, vs = g.vertices, fs = g.faces
            let base = UInt32(V.count)
            let vb = vs.buffer.contents()
            for i in 0..<vs.count {
                let p = vb.advanced(by: vs.offset + i * vs.stride).assumingMemoryBound(to: Float.self)
                let w = a.transform * SIMD4<Float>(p[0], p[1], p[2], 1)
                let u = Double(w.x * x.c + w.z * x.s), v = Double(-w.x * x.s + w.z * x.c)
                V.append(SIMD3<Float>(Float(u - x.offX), Float(-v - x.offY), w.y - x.floor))
                C.append(contentsOf: [170, 170, 170])
            }
            let fb = fs.buffer.contents()
            let cls = g.classification
            for k in 0..<fs.count {
                var ids = [UInt32](repeating: 0, count: 3)
                for j in 0..<3 {
                    let off = (k * 3 + j) * fs.bytesPerIndex
                    ids[j] = fs.bytesPerIndex == 4 ? fb.load(fromByteOffset: off, as: UInt32.self)
                                                   : UInt32(fb.load(fromByteOffset: off, as: UInt16.self))
                }
                var c: UInt8 = 0
                if let cls, k < cls.count {
                    c = cls.buffer.contents().load(fromByteOffset: cls.offset + k * cls.stride, as: UInt8.self)
                }
                let rgb: [UInt8]
                switch ARMeshClassification(rawValue: Int(c)) {
                case .wall: rgb = [232, 225, 212]
                case .floor: rgb = [196, 160, 120]
                case .ceiling: rgb = [240, 240, 236]
                case .door: rgb = [120, 150, 200]
                case .window: rgb = [150, 200, 230]
                default: rgb = [170, 170, 170]
                }
                for j in 0..<3 {
                    let vi = Int(base + ids[j]) * 3
                    C[vi] = rgb[0]; C[vi + 1] = rgb[1]; C[vi + 2] = rgb[2]
                }
                if ARMeshClassification(rawValue: Int(c)) == .ceiling { Ft += ids.map { $0 + base } }
                else { Fm += ids.map { $0 + base } }
            }
        }
        guard !V.isEmpty else { return "" }
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        for p in V { mn = simd_min(mn, p) }
        var d = Data(); d.reserveCapacity(24 + V.count * 9 + (Fm.count + Ft.count) * 4 + 8)
        func i32(_ v: Int32) { var y = v.littleEndian; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        func f32(_ v: Float) { var y = v; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        func u16(_ v: Float) { var y = UInt16(max(0, min(65535, (v * 1000).rounded()))).littleEndian; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        func pad() { while d.count % 4 != 0 { d.append(0) } }
        i32(Int32(V.count)); i32(Int32(Fm.count / 3)); i32(Int32(Ft.count / 3)); f32(mn.x); f32(mn.z); f32(mn.y)
        for p in V { let q = p - mn; u16(q.x); u16(q.z); u16(q.y) }
        pad(); d.append(contentsOf: C); pad()
        for i in Fm + Ft { var y = i.littleEndian; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        return d.base64EncodedString()
    }

    /// Medidas do Bosch (origem e direção do telemóvel, deriva corrigida) no referencial do LAS, em JSON.
    func boschForViewer(_ marks: [LaserMark], transforms: [UUID: simd_float4x4]) -> String {
        guard let x = Self.lastXform, !marks.isEmpty else { return "[]" }
        var out: [[String: Any]] = []
        for m in marks {
            let c = m.poseColunas
            guard c.count == 4, c.allSatisfy({ $0.count == 4 }) else { continue }
            var pose = simd_float4x4(SIMD4<Float>(c[0][0], c[0][1], c[0][2], c[0][3]), SIMD4<Float>(c[1][0], c[1][1], c[1][2], c[1][3]),
                                     SIMD4<Float>(c[2][0], c[2][1], c[2][2], c[2][3]), SIMD4<Float>(c[3][0], c[3][1], c[3][2], c[3][3]))
            if m.corrigido != true, let aid = m.anchorId, let kf = keyframes.first(where: { $0.id.uuidString == aid }),
               let a = transforms[kf.id] {
                pose = a * kf.initial.inverse * pose
            }
            let o = pose.columns.3, d = -pose.columns.2
            func plan(_ px: Float, _ pz: Float) -> (Double, Double) {
                (Double(px * x.c + pz * x.s), Double(-px * x.s + pz * x.c))
            }
            let (ou, ov) = plan(o.x, o.z), (du, dv) = plan(d.x, d.z)
            var e: [String: Any] = ["id": m.id, "m": m.metros, "tipo": m.tipo,
                                    "o": [ou - x.offX, -ov - x.offY, Double(o.y - x.floor)],
                                    "d": [du, -dv, Double(d.y)]]
            if let v = m.vao { e["vao"] = v }
            if let a = m.pontaA, let b = m.pontaB {
                let (au, av) = plan(a[0], a[2]), (bu, bv) = plan(b[0], b[2])
                e["a"] = [au - x.offX, -av - x.offY, Double(a[1] - x.floor)]
                e["b"] = [bu - x.offX, -bv - x.offY, Double(b[1] - x.floor)]
            }
            out.append(e)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: out), let str = String(data: data, encoding: .utf8) else { return "[]" }
        return str
    }

    @discardableResult
    static func writeLAS(_ voxels: [Int64: Voxel], to url: URL, norteMundo: SIMD2<Float>? = nil) throws -> ([SIMD3<Float>], [SIMD3<UInt16>]) {
        var pts: [SIMD3<Float>] = []
        var cols: [SIMD3<UInt16>] = []
        pts.reserveCapacity(voxels.count); cols.reserveCapacity(voxels.count)
        for (_, v) in voxels {
            let n = Float(v.n)
            pts.append(SIMD3<Float>(v.sx / n, v.sy / n, v.sz / n))
            let r = UInt16(max(0, min(255, (v.r / n).rounded()))) &* 257
            let g = UInt16(max(0, min(255, (v.g / n).rounded()))) &* 257
            let b = UInt16(max(0, min(255, (v.b / n).rounded()))) &* 257
            cols.append(SIMD3<UInt16>(r, g, b))
        }
        guard !pts.isEmpty else { return ([], []) }
        // chão: moda das alturas na metade inferior (bins de 1 cm)
        var ymin = Float.greatestFiniteMagnitude, ymax = -Float.greatestFiniteMagnitude
        for p in pts { ymin = min(ymin, p.y); ymax = max(ymax, p.y) }
        let nb = max(1, Int((ymax - ymin) / 0.01) + 1)
        var hist = [Int](repeating: 0, count: nb)
        for p in pts { hist[min(nb - 1, Int((p.y - ymin) / 0.01))] += 1 }
        var best = 0
        for i in 0..<(nb / 2 + 1) where hist[i] > hist[best] { best = i }
        let floor = ymin + Float(best) * 0.01
        // orientação: ângulo que torna as paredes (1,3–2,2 m) mais nítidas em planta
        var wall: [SIMD2<Float>] = []
        let step = max(1, pts.count / 400_000)
        var i = 0
        while i < pts.count {
            let p = pts[i]; let h = p.y - floor
            if h > 1.3 && h < 2.2 { wall.append(SIMD2<Float>(p.x, p.z)) }
            i += step
        }
        if wall.count > 60_000 {
            let k = wall.count / 60_000
            wall = stride(from: 0, to: wall.count, by: k).map { wall[$0] }
        }
        var bestAng: Float = 0
        var bestScore: Double = -1
        let bins = 6000
        var bu = [Int32](repeating: 0, count: bins), bv = [Int32](repeating: 0, count: bins)
        var a: Float = 0
        while a < 90 {
            let t = a * .pi / 180, c = cos(t), sn = sin(t)
            for j in 0..<bins { bu[j] = 0; bv[j] = 0 }
            for w in wall {
                let u = w.x * c + w.y * sn, v = -w.x * sn + w.y * c
                let iu = Int(u / 0.02) + bins / 2, iv = Int(v / 0.02) + bins / 2
                if iu >= 0 && iu < bins { bu[iu] += 1 }
                if iv >= 0 && iv < bins { bv[iv] += 1 }
            }
            var sc: Double = 0
            for j in 0..<bins { sc += Double(bu[j]) * Double(bu[j]) + Double(bv[j]) * Double(bv[j]) }
            if sc > bestScore { bestScore = sc; bestAng = a }
            a += 0.25
        }
        let t = bestAng * .pi / 180, c = cos(t), sn = sin(t)
        // Norte (medido pela bússola) no referencial da planta
        let m = norteMundo ?? SIMD2<Float>(0, -1)
        let nx = Double(m.x * c + m.y * sn), ny = -Double(-m.x * sn + m.y * c)
        var az = atan2(nx, ny) * 180 / .pi; if az < 0 { az += 360 }
        let norte: [String: Any] = ["norte_planta_xy": [nx, ny], "angulo_desde_eixo_Y_graus": az,
                                    "nota": norteMundo == nil ? "Sem leitura da bússola: norte NÃO determinado." : "Seta do norte no referencial do nuvem_CAD.las / DXF. Bússola do iPhone: confirmar no local."]
        if let nd = try? JSONSerialization.data(withJSONObject: norte, options: [.prettyPrinted]) {
            try? nd.write(to: url.deletingLastPathComponent().appendingPathComponent("norte.json"))
        }
        var out = [SIMD3<Double>](); out.reserveCapacity(pts.count)
        var mn = SIMD3<Double>(repeating: .greatestFiniteMagnitude), mx = SIMD3<Double>(repeating: -.greatestFiniteMagnitude)
        for p in pts {
            let u = Double(p.x * c + p.z * sn), v = Double(-p.x * sn + p.z * c)
            let q = SIMD3<Double>(u, -v, Double(p.y - floor))
            out.append(q); mn = simd_min(mn, q); mx = simd_max(mx, q)
        }
        let offX = (mn.x * 1000).rounded(.down) / 1000, offY = (mn.y * 1000).rounded(.down) / 1000
        lastXform = (c, sn, floor, offX, offY)
        mx.x -= offX; mx.y -= offY; mn.x -= offX; mn.y -= offY
        var hd = Data()
        func u8(_ x: UInt8) { hd.append(x) }
        func u16(_ x: UInt16) { var y = x.littleEndian; withUnsafeBytes(of: &y) { hd.append(contentsOf: $0) } }
        func u32(_ x: UInt32) { var y = x.littleEndian; withUnsafeBytes(of: &y) { hd.append(contentsOf: $0) } }
        func f64(_ x: Double) { var y = x; withUnsafeBytes(of: &y) { hd.append(contentsOf: $0) } }
        func txt(_ s: String, _ n: Int) { var b = Array(s.utf8.prefix(n)); while b.count < n { b.append(0) }; hd.append(contentsOf: b) }
        hd.append(contentsOf: Array("LASF".utf8)); u16(0); u16(0); hd.append(Data(count: 16)); u8(1); u8(2)
        txt("iPhone LiDAR", 32); txt("Levantamento LiDAR", 32)
        let cal = Calendar(identifier: .gregorian); let now = Date()
        u16(UInt16(cal.ordinality(of: .day, in: .year, for: now) ?? 1)); u16(UInt16(cal.component(.year, from: now)))
        u16(227); u32(227); u32(0); u8(2); u16(26); u32(UInt32(out.count))
        u32(UInt32(out.count)); u32(0); u32(0); u32(0); u32(0)
        f64(0.001); f64(0.001); f64(0.001); f64(0); f64(0); f64(0)
        f64(mx.x); f64(mn.x); f64(mx.y); f64(mn.y); f64(mx.z); f64(mn.z)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        handle.write(hd)
        var buf = Data(); buf.reserveCapacity(1 << 20)
        func p32(_ x: Int32) { var y = x.littleEndian; withUnsafeBytes(of: &y) { buf.append(contentsOf: $0) } }
        func p16(_ x: UInt16) { var y = x.littleEndian; withUnsafeBytes(of: &y) { buf.append(contentsOf: $0) } }
        for (k, q) in out.enumerated() {
            p32(Int32(((q.x - offX) * 1000).rounded())); p32(Int32(((q.y - offY) * 1000).rounded())); p32(Int32((q.z * 1000).rounded()))
            p16(0); buf.append(9); buf.append(1); buf.append(0); buf.append(0); p16(0)
            let cl = cols[k]; p16(cl.x); p16(cl.y); p16(cl.z)
            if buf.count > (1 << 20) { handle.write(buf); buf.removeAll(keepingCapacity: true) }
        }
        if !buf.isEmpty { handle.write(buf) }
        let cad: [SIMD3<Float>] = out.map { SIMD3<Float>(Float($0.x - offX), Float($0.y - offY), Float($0.z)) }
        return (cad, cols)
    }

    /// Visualizador 3D autónomo (HTML com three.js e a nuvem embutidos; abre sem internet, no iPhone ou no PC).
    static func writeViewer(_ pts: [SIMD3<Float>], _ cols: [SIMD3<UInt16>], template: URL,
                            titulo: String, subtitulo: String, bosch: String, malha: String = "", medidas: String = "[]", to url: URL) throws {
        guard !pts.isEmpty else { return }
        let maxN = 1_500_000
        var sel: [Int]
        if pts.count > maxN {
            let step = Double(pts.count) / Double(maxN)
            sel = (0..<maxN).map { Int(Double($0) * step) }
        } else {
            sel = Array(0..<pts.count)
        }
        // altura do teto: moda das alturas acima de 1,5 m
        var hist = [Int](repeating: 0, count: 300)
        for i in sel {
            let h = pts[i].z
            if h > 1.5 && h < 4.5 { hist[min(299, Int((h - 1.5) / 0.01))] += 1 }
        }
        var hb = 0
        for k in 0..<300 where hist[k] > hist[hb] { hb = k }
        let ceil = 1.5 + Float(hb) * 0.01
        var main: [Int] = [], teto: [Int] = []
        for i in sel { if pts[i].z > ceil - 0.10 { teto.append(i) } else { main.append(i) } }
        let ordem = main + teto
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        for i in ordem { mn = simd_min(mn, pts[i]) }
        var d = Data()
        d.reserveCapacity(20 + ordem.count * 9)
        func i32(_ x: Int32) { var y = x.littleEndian; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        func f32(_ x: Float) { var y = x; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        func u16(_ x: Float) { var y = UInt16(max(0, min(65535, (x * 1000).rounded()))).littleEndian; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        i32(Int32(main.count)); i32(Int32(teto.count)); f32(mn.x); f32(mn.z); f32(mn.y)
        for i in ordem { let p = pts[i] - mn; u16(p.x); u16(p.z); u16(p.y) }
        for i in ordem { let c = cols[i]; d.append(UInt8(c.x / 257)); d.append(UInt8(c.y / 257)); d.append(UInt8(c.z / 257)) }
        var html = try String(contentsOf: template, encoding: .utf8)
        html = html.replacingOccurrences(of: "%%TITULO%%", with: titulo)
        html = html.replacingOccurrences(of: "%%SUBTITULO%%", with: subtitulo)
        html = html.replacingOccurrences(of: "%%BOSCH%%", with: bosch)
        html = html.replacingOccurrences(of: "%%MALHA%%", with: malha)
        html = html.replacingOccurrences(of: "%%MEDIDAS%%", with: medidas)
        html = html.replacingOccurrences(of: "%%DADOS%%", with: d.base64EncodedString())
        try html.write(to: url, atomically: true, encoding: .utf8)
    }

    func writePhotoIndex(to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: ["fotos": photos], options: [.prettyPrinted])
        try data.write(to: url)
    }
}

/// Formata contagens à portuguesa (1 234 567).
func formatCount(_ n: Int) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.locale = Locale(identifier: "pt_PT")
    return f.string(from: NSNumber(value: n)) ?? "\(n)"
}

/// Texto de aviso para o operador, a partir do estado do seguimento e da qualidade da profundidade.
func captureWarning(tracking: ARCamera.TrackingState, stats: AnchoredCloud.Stats) -> String? {
    switch tracking {
    case .notAvailable: return "Localização indisponível"
    case .limited(let reason):
        switch reason {
        case .excessiveMotion: return "Mova o telemóvel mais devagar"
        case .insufficientFeatures: return "Pouco detalhe visível — aponte para zonas com textura / mais luz"
        case .initializing: return "A inicializar — mova lentamente"
        case .relocalizing: return "A relocalizar — volte a uma zona já captada"
        @unknown default: return "Localização limitada"
        }
    case .normal: break
    }
    if stats.speed > 0.9 { return "Demasiado rápido — abrande para medir bem" }
    if stats.revisiting { return "Zona já captada — avance (as repassagens não são gravadas)" }
    if stats.frames > 5 && stats.goodDepthRatio < 0.25 {
        return "Pouca profundidade útil — mantenha-se a 0,5–3,5 m das paredes (vidro ou espelho?)"
    }
    return nil
}

/// Medida do medidor laser registada durante a captura, com foto e posição do telemóvel.
struct LaserMark: Codable {
    var id: String
    var metros: Double
    var timestamp: TimeInterval
    var foto: String
    var poseColunas: [[Float]]
    var anchorId: String?
    /// "livre", "ponta_parede_A", "ponta_parede_B" ou "largura_vao"
    var tipo: String = "livre"
    /// Vão a que a medida pertence (quando tipo = largura_vao)
    var vao: String? = nil
    /// Pontas da medida marcadas com a mira (onde encostou o Bosch / onde bateu o laser)
    var pontaA: [Float]? = nil
    var pontaB: [Float]? = nil
    /// Âncoras ARKit próprias (pose, A, B): no fim as coordenadas são substituídas pelas finais
    var ancoras: [String: String]? = nil
    /// true = coordenadas já no referencial final da nuvem (não aplicar correção por keyframe)
    var corrigido: Bool? = nil
    /// Divisão onde foi tirada
    var divisao: String? = nil
}

/// Divisão identificada ao entrar (nome + posição do telemóvel).
struct Divisao: Codable {
    var nome: String
    var ponto: [Float]
    var timestamp: TimeInterval
    var ancora: String? = nil
}

/// Nota: fotografia, ponto apontado e texto (equipamentos, contadores, pontos de água…).
struct Nota: Codable {
    var id: String
    var texto: String
    var ponto: [Float]?
    var poseColunas: [[Float]]
    var foto: String
    var divisao: String?
    var ancoras: [String: String]? = nil
    var corrigido: Bool? = nil
}

/// Vão ou elemento marcado durante a captura (porta, janela, roupeiro, lareira, escada…).
struct VaoMark: Codable {
    var id: String
    var categoria: String          // porta, janela, roupeiro, outro
    var tipo: String               // ex.: "1 folha", "Correr", "Lareira"
    var dobradica: String?         // "esquerda"/"direita", vista de quem marcou
    var abre: String?              // "para_mim"/"para_longe", em relação a quem marcou
    var ponto: [Float]?            // ponto da mira na superfície (mundo, m)
    var poseColunas: [[Float]]     // pose da câmara no momento da marcação
    var foto: String
    var anchorId: String?
    var timestamp: TimeInterval
    var larguraBosch: Double?
    var dobradicaPonto: [Float]? = nil     // ombreira do lado das dobradiças (mundo, m)
    var ombreiraPonto: [Float]? = nil      // ombreira do lado do puxador (mundo, m)
    var larguraLiDAR: Double? = nil        // distância entre as duas ombreiras
    var paredeRefPonto: [Float]? = nil      // ponto na parede de referência (para posicionar o vão)
    var distanciaParedeLiDAR: Double? = nil // ombreira mais próxima → parede de referência (LiDAR)
    var distanciaParedeBosch: Double? = nil // a mesma distância medida com o Bosch
    var ancoras: [String: String]? = nil   // âncora própria de cada ponto (ponto, dobradica, ombreira, peitoril, verga, pose)
    var corrigido: Bool? = nil             // true = pontos já no referencial final da nuvem
    var peitorilPonto: [Float]? = nil      // parte de baixo do vão (janelas)
    var vergaPonto: [Float]? = nil         // parte de cima do vão (verga)
    var pontos: [[Float]]? = nil           // elementos (pilar, quadro, viga, curva…): pontos marcados
    var divisao: String? = nil
    var larguraPosicao: Double? = nil      // estimativa sem Bosch: iPhone → ombreira marcada
    var alturaDigitada: Double? = nil      // altura do vão escolhida ou escrita
    var larguraDigitada: Double? = nil     // largura escrita à mão (fita)
    var dimensoes: String? = nil           // tamanho escrito à mão (quadro, AC)
    var peitoril: Double? = nil            // altura do peitoril (0 = até ao chão)
    var distanciaEsquerda: Double? = nil   // vão → canto esquerdo, visto de frente
    var distanciaDireita: Double? = nil    // vão → canto direito
    var espessuraParede: Double? = nil
    var ladoPuxador: String? = nil         // "esquerda"/"direita", visto por quem marcou
    var ladoPontoMarcado: String? = nil    // ombreira apontada: "esquerda"
    var pontoForaDaParede: Bool? = nil     // aviso aceite com «Manter assim»
}

/// Delegate da sessão AR do modo HD (fila própria, fora da thread principal).
final class LiDARSessionHandler: NSObject, ARSessionDelegate {
    let cloud: AnchoredCloud
    var photoFolder: URL?
    private(set) var marks: [LaserMark] = []
    private(set) var vaos: [VaoMark] = []
    private(set) var divisoes: [Divisao] = []
    private(set) var notas: [Nota] = []
    var divisaoAtual: String?
    private var pendingMarks: [(Double, String, String?)] = []
    var onMarkSaved: ((LaserMark) -> Void)?
    private let ci = CIContext()

    /// Chamar na fila do delegate: a medida é gravada com o próximo frame.
    func addLaser(_ m: Double, tipo: String = "livre", vao: String? = nil) { pendingMarks.append((m, tipo, vao)) }

    private var pendingEdits: [String: [(inout LaserMark) -> Void]] = [:]

    /// Altera uma medida (associar a um vão, pontas marcadas). Se ainda não foi gravada, aplica quando for.
    func editMark(_ id: String, _ f: @escaping (inout LaserMark) -> Void) {
        if let i = marks.firstIndex(where: { $0.id == id }) { f(&marks[i]); linkVao(marks[i]) }
        else { pendingEdits[id, default: []].append(f) }
    }

    private func linkVao(_ m: LaserMark) {
        guard let vao = m.vao, let i = vaos.firstIndex(where: { $0.id == vao }) else { return }
        if m.tipo == "largura_vao" { vaos[i].larguraBosch = m.metros }
        if m.tipo == "distancia_parede" { vaos[i].distanciaParedeBosch = m.metros }
        if m.tipo == "altura_vao" { vaos[i].alturaDigitada = m.metros }
        if m.tipo == "peitoril" { vaos[i].peitoril = m.metros }
        if m.tipo == "distancia_esq" { vaos[i].distanciaEsquerda = m.metros }
        if m.tipo == "distancia_dir" { vaos[i].distanciaDireita = m.metros }
        if m.tipo == "espessura" { vaos[i].espessuraParede = m.metros }
    }

    /// No fim: substitui os pontos e poses pelas posições finais das respetivas âncoras (deriva e bússola corrigidas).
    func applyFinalAnchors(_ transforms: [UUID: simd_float4x4]) {
        var T: [String: simd_float4x4] = [:]
        for (id, t) in transforms { T[id.uuidString] = t }
        applyFinalExtras(T)
        func pos(_ id: String?) -> [Float]? { id.flatMap { T[$0] }.map { [$0.columns.3.x, $0.columns.3.y, $0.columns.3.z] } }
        func cols(_ t: simd_float4x4) -> [[Float]] { [t.columns.0, t.columns.1, t.columns.2, t.columns.3].map { [$0.x, $0.y, $0.z, $0.w] } }
        for i in marks.indices {
            guard let an = marks[i].ancoras, let pid = an["pose"], let tp = T[pid] else { continue }
            marks[i].poseColunas = cols(tp)
            if let p = pos(an["A"]) { marks[i].pontaA = p }
            if let p = pos(an["B"]) { marks[i].pontaB = p }
            marks[i].corrigido = true
        }
        for i in vaos.indices {
            guard let an = vaos[i].ancoras else { continue }
            var ok = false
            if let p = pos(an["ponto"]) { vaos[i].ponto = p; ok = true }
            if let p = pos(an["dobradica"]) { vaos[i].dobradicaPonto = p; ok = true }
            if let p = pos(an["ombreira"]) { vaos[i].ombreiraPonto = p; ok = true }
            if let p = pos(an["peitoril"]) { vaos[i].peitorilPonto = p; ok = true }
            if let p = pos(an["verga"]) { vaos[i].vergaPonto = p; ok = true }
            if let p = pos(an["parede"]) { vaos[i].paredeRefPonto = p; ok = true }
            if let pid = an["pose"], let tp = T[pid] { vaos[i].poseColunas = cols(tp) }
            if var pts = vaos[i].pontos {
                for k in pts.indices { if let p = pos(an["p\(k)"]) { pts[k] = p; ok = true } }
                vaos[i].pontos = pts
            }
            if let a = vaos[i].dobradicaPonto, let b = vaos[i].ombreiraPonto {
                vaos[i].larguraLiDAR = Double(hypot(a[0] - b[0], a[2] - b[2]))
            }
            if ok { vaos[i].corrigido = true }
        }
    }

    /// Chamar depois de applyFinalAnchors: divisões e notas no referencial final.
    private func applyFinalExtras(_ T: [String: simd_float4x4]) {
        func pos(_ id: String?) -> [Float]? { id.flatMap { T[$0] }.map { [$0.columns.3.x, $0.columns.3.y, $0.columns.3.z] } }
        for i in divisoes.indices { if let p = pos(divisoes[i].ancora) { divisoes[i].ponto = p } }
        for i in notas.indices {
            guard let an = notas[i].ancoras else { continue }
            if let p = pos(an["ponto"]) { notas[i].ponto = p; notas[i].corrigido = true }
            if let pid = an["pose"], let tp = T[pid] {
                notas[i].poseColunas = [tp.columns.0, tp.columns.1, tp.columns.2, tp.columns.3].map { [$0.x, $0.y, $0.z, $0.w] }
            }
        }
    }

    func restaurar(vaos: [VaoMark], marks: [LaserMark], divisoes: [Divisao], notas: [Nota]) {
        self.vaos = vaos; self.marks = marks; self.divisoes = divisoes; self.notas = notas
    }

    /// Chamar na fila do delegate. Grava a foto do momento da marcação.
    func addDivisao(_ d: Divisao) { divisoes.append(d); divisaoAtual = d.nome }

    func addNota(_ n: Nota, jpeg: Data?) {
        if let folder = photoFolder, let jpeg { try? jpeg.write(to: folder.appendingPathComponent(n.foto)) }
        notas.append(n)
    }

    /// Leitura errada do medidor: fica no ficheiro como "anulada" e deixa de contar no vão.
    func anularMedida(_ id: String, metros: Double, vao: String?) {
        editMark(id) { m in m.tipo = "anulada"; m.vao = nil }
        guard let vao, let i = vaos.firstIndex(where: { $0.id == vao }) else { return }
        if vaos[i].larguraBosch == metros { vaos[i].larguraBosch = nil }
        if vaos[i].distanciaParedeBosch == metros { vaos[i].distanciaParedeBosch = nil }
        if vaos[i].alturaDigitada == metros { vaos[i].alturaDigitada = nil }
        if vaos[i].peitoril == metros { vaos[i].peitoril = nil }
        if vaos[i].distanciaEsquerda == metros { vaos[i].distanciaEsquerda = nil }
        if vaos[i].distanciaDireita == metros { vaos[i].distanciaDireita = nil }
        if vaos[i].espessuraParede == metros { vaos[i].espessuraParede = nil }
    }

    func removeVao(_ id: String) {
        guard let i = vaos.firstIndex(where: { $0.id == id }) else { return }
        for k in marks.indices where marks[k].vao == id { marks[k].tipo = "anulada"; marks[k].vao = nil }
        if let folder = photoFolder { try? FileManager.default.removeItem(at: folder.appendingPathComponent(vaos[i].foto)) }
        vaos.remove(at: i)
    }

    /// Valor escrito ou escolhido no ecrã (substitui uma leitura anterior do medidor).
    func setValor(_ id: String, _ tipo: String, _ v: Double) {
        guard let i = vaos.firstIndex(where: { $0.id == id }) else { return }
        for k in marks.indices where marks[k].vao == id && marks[k].tipo == tipo { marks[k].tipo = "anulada"; marks[k].vao = nil }
        switch tipo {
        case "largura_vao": vaos[i].larguraBosch = nil; vaos[i].larguraDigitada = v
        case "altura_vao": vaos[i].alturaDigitada = v
        case "peitoril": vaos[i].peitoril = v
        case "distancia_esq": vaos[i].distanciaEsquerda = v
        case "distancia_dir": vaos[i].distanciaDireita = v
        case "espessura": vaos[i].espessuraParede = v
        default: break
        }
    }

    func setPuxador(_ id: String, _ lado: String) {
        guard let i = vaos.firstIndex(where: { $0.id == id }) else { return }
        vaos[i].ladoPuxador = lado
        vaos[i].dobradica = lado == "esquerda" ? "direita" : "esquerda"
    }

    func setDimensoes(_ id: String, _ texto: String) {
        if let i = vaos.firstIndex(where: { $0.id == id }) { vaos[i].dimensoes = texto }
    }

    func addVao(_ v: VaoMark, jpeg: Data?) {
        var v = v
        v.anchorId = cloud.currentKeyframeId?.uuidString
        v.divisao = divisaoAtual
        if let folder = photoFolder, let jpeg { try? jpeg.write(to: folder.appendingPathComponent(v.foto)) }
        vaos.append(v)
        for m in marks where m.vao == v.id { linkVao(m) }   // medidas Bosch tiradas antes de o vão ficar gravado
    }

    private func saveMarks(_ frame: ARFrame) {
        guard !pendingMarks.isEmpty else { return }
        let values = pendingMarks
        pendingMarks.removeAll()
        let t = frame.camera.transform
        let pose = [t.columns.0, t.columns.1, t.columns.2, t.columns.3].map { [$0.x, $0.y, $0.z, $0.w] }
        for (v, tipo, vao) in values {
            let id = "M\(marks.count + 1)"
            let name = "medida_\(id).jpg"
            if let folder = photoFolder, let cs = CGColorSpace(name: CGColorSpace.sRGB),
               let data = ci.jpegRepresentation(of: CIImage(cvPixelBuffer: frame.capturedImage), colorSpace: cs,
                                                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8]) {
                try? data.write(to: folder.appendingPathComponent(name))
            }
            var mark = LaserMark(id: id, metros: v, timestamp: frame.timestamp, foto: name, poseColunas: pose,
                                 anchorId: cloud.currentKeyframeId?.uuidString, tipo: tipo, vao: vao)
            let a = ARAnchor(name: "medida_\(id)", transform: t)
            session?.add(anchor: a)
            mark.ancoras = ["pose": a.identifier.uuidString]
            mark.divisao = divisaoAtual
            for e in pendingEdits[id] ?? [] { e(&mark) }
            pendingEdits[id] = nil
            marks.append(mark)
            linkVao(mark)
            onMarkSaved?(mark)
        }
    }
    weak var session: ARSession?
    var capturing = true                         // alterado apenas na fila do delegate
    var onStatus: ((String?, AnchoredCloud.Stats, Bool, Bool) -> Void)?
    var vigia = VigiaPosicao()
    let bussola = Bussola()
    private(set) var transformacoes: [UUID: simd_float4x4] = [:]
    private var ultimaGravacao: TimeInterval = 0
    var onError: ((Error) -> Void)?
    private var lastStatusPush: TimeInterval = 0

    init(cloud: AnchoredCloud) {
        self.cloud = cloud
        super.init()
        cloud.requestAnchor = { [weak self] anchor in
            DispatchQueue.main.async { self?.session?.add(anchor: anchor) }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let t = frame.timestamp
        saveMarks(frame)
        var normal = false, relocalizar = false
        switch frame.camera.trackingState {
        case .normal: normal = true
        case .limited(.relocalizing): relocalizar = true
        default: break
        }
        let antes = vigia.perdido
        vigia.atualizar(posicao: AnchoredCloud.position(frame.camera.transform), t: t, normal: normal, relocalizar: relocalizar)
        if vigia.perdido && !antes { cloud.fecharAncora() }
        let calor = ProcessInfo.processInfo.thermalState
        cloud.intervalo = calor == .serious || calor == .critical ? 0.4 : 0.2
        if capturing && !vigia.perdido { cloud.process(frame) }
        if t - lastStatusPush > 0.5 {
            lastStatusPush = t
            var aviso = captureWarning(tracking: frame.camera.trackingState, stats: cloud.stats)
            if calor == .serious { aviso = aviso ?? "iPhone quente: a app abrandou. Se puder, termine em breve." }
            onStatus?(aviso, cloud.stats, vigia.perdido, calor == .critical)
        }
        if t - ultimaGravacao > 3 {
            ultimaGravacao = t
            bussola.amostrar(camara: frame.camera.transform)
            cloud.norteMundo = bussola.norteMundo
            for a in frame.anchors { transformacoes[a.identifier] = a.transform }
            gravarRascunho()
        }
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    func session(_ session: ARSession, didFailWithError error: Error) {
        onError?(error)
    }
}
