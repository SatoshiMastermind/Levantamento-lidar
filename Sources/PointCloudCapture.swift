import Foundation
import ARKit
import CoreImage
import ImageIO
import simd

/// Acumula, a partir do sensor de profundidade LiDAR, uma nuvem de pontos colorida em grelha (voxel).
/// Cada voxel guarda a MÉDIA de todas as leituras que lá caem — várias passagens reduzem o ruído.
/// Também guarda fotografias-chave com a pose exata da câmara (para referência e fotogrametria).
final class PointCloudAccumulator {

    struct Voxel {
        var sx: Float = 0, sy: Float = 0, sz: Float = 0
        var r: Float = 0, g: Float = 0, b: Float = 0
        var n: UInt32 = 0
    }

    let voxelSize: Float
    let minDepth: Float = 0.25
    let maxDepth: Float = 4.5          // o LiDAR é mais preciso de perto
    private(set) var voxels: [Int64: Voxel] = [:]
    private(set) var framesUsed = 0
    private(set) var photos: [[String: Any]] = []

    private var lastTransform: simd_float4x4?
    private var lastTimestamp: TimeInterval = 0
    private var lastPhotoTransform: simd_float4x4?
    private let photoFolder: URL
    private let ciContext = CIContext()

    init(voxelSize: Float, photoFolder: URL) {
        self.voxelSize = voxelSize
        self.photoFolder = photoFolder
    }

    var pointCount: Int { voxels.count }

    private static func moved(_ a: simd_float4x4, _ b: simd_float4x4, dist: Float, angleDeg: Float) -> Bool {
        let pa = SIMD3<Float>(a.columns.3.x, a.columns.3.y, a.columns.3.z)
        let pb = SIMD3<Float>(b.columns.3.x, b.columns.3.y, b.columns.3.z)
        if simd_length(pa - pb) > dist { return true }
        let fa = -SIMD3<Float>(a.columns.2.x, a.columns.2.y, a.columns.2.z)
        let fb = -SIMD3<Float>(b.columns.2.x, b.columns.2.y, b.columns.2.z)
        let cosang = simd_dot(simd_normalize(fa), simd_normalize(fb))
        return cosang < cos(angleDeg * .pi / 180)
    }

    private func key(_ p: SIMD3<Float>) -> Int64 {
        let ix = Int64((p.x / voxelSize).rounded(.down)) + (1 << 20)
        let iy = Int64((p.y / voxelSize).rounded(.down)) + (1 << 20)
        let iz = Int64((p.z / voxelSize).rounded(.down)) + (1 << 20)
        return (ix << 42) | (iy << 21) | iz
    }

    /// Chamado na fila do delegate da sessão AR.
    func process(_ frame: ARFrame) {
        guard case .normal = frame.camera.trackingState else { return }
        let camT = frame.camera.transform
        // no máximo ~10 integrações por segundo
        if frame.timestamp - lastTimestamp < 0.1 { return }

        // Integra apenas quando a câmara se move (evita somar o mesmo frame dezenas de vezes)
        if let last = lastTransform, !Self.moved(last, camT, dist: 0.03, angleDeg: 3) { return }
        lastTransform = camT
        lastTimestamp = frame.timestamp

        guard let depthData = frame.sceneDepth,   // profundidade em bruto (sem suavização temporal)
              let confMap = depthData.confidenceMap else { return }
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

        // Intrínsecos referem-se à imagem a cores; reescala para a resolução do mapa de profundidade.
        let K = frame.camera.intrinsics
        let sxK = Float(dw) / Float(iw), syK = Float(dh) / Float(ih)
        let fx = K[0][0] * sxK, fy = K[1][1] * syK
        let cx = K[2][0] * sxK, cy = K[2][1] * syK
        let imgScaleX = Float(iw) / Float(dw), imgScaleY = Float(ih) / Float(dh)

        for v in 0..<dh {
            let dRowPtr = dBase.advanced(by: v * dRow).assumingMemoryBound(to: Float32.self)
            let cRowPtr = cBase.advanced(by: v * cRow).assumingMemoryBound(to: UInt8.self)
            for u in 0..<dw {
                // só confiança ALTA (2)
                guard cRowPtr[u] >= 2 else { continue }
                let d = dRowPtr[u]
                guard d >= minDepth, d <= maxDepth else { continue }

                // Sistema da câmara ARKit: x direita, y cima, z para trás
                let xc = (Float(u) - cx) * d / fx
                let yc = -(Float(v) - cy) * d / fy
                let w4 = camT * SIMD4<Float>(xc, yc, -d, 1)
                let p = SIMD3<Float>(w4.x, w4.y, w4.z)

                // cor (YCbCr → RGB)
                let px = min(Int(Float(u) * imgScaleX), iw - 1)
                let py = min(Int(Float(v) * imgScaleY), ih - 1)
                let Y = Float(yBase.advanced(by: py * yRow + px).assumingMemoryBound(to: UInt8.self).pointee)
                let uvPtr = uvBase.advanced(by: (py / 2) * uvRow + (px / 2) * 2).assumingMemoryBound(to: UInt8.self)
                let Cb = Float(uvPtr[0]) - 128, Cr = Float(uvPtr[1]) - 128
                let R = Y + 1.402 * Cr
                let G = Y - 0.344136 * Cb - 0.714136 * Cr
                let B = Y + 1.772 * Cb

                let k = key(p)
                var vx = voxels[k] ?? Voxel()
                vx.sx += p.x; vx.sy += p.y; vx.sz += p.z
                vx.r += R; vx.g += G; vx.b += B
                vx.n += 1
                voxels[k] = vx
            }
        }
        framesUsed += 1

        // Foto-chave a cada ~0,8 m ou 25°
        if lastPhotoTransform == nil || Self.moved(lastPhotoTransform!, camT, dist: 0.8, angleDeg: 25) {
            lastPhotoTransform = camT
            savePhoto(image: image, camera: frame.camera, timestamp: frame.timestamp)
        }
    }

    private func savePhoto(image: CVPixelBuffer, camera: ARCamera, timestamp: TimeInterval) {
        let index = photos.count + 1
        let name = String(format: "foto_%04d.jpg", index)
        let url = photoFolder.appendingPathComponent(name)
        let ci = CIImage(cvPixelBuffer: image)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let data = ciContext.jpegRepresentation(of: ci, colorSpace: cs,
                                                      options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.85])
        else { return }
        try? data.write(to: url)
        let t = camera.transform
        let K = camera.intrinsics
        photos.append([
            "ficheiro": name,
            "timestamp": timestamp,
            "resolucao": [CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image)],
            // matriz 4x4 câmara→mundo, por colunas
            "pose_colunas": [t.columns.0, t.columns.1, t.columns.2, t.columns.3].map { [$0.x, $0.y, $0.z, $0.w] },
            "intrinsecos": ["fx": K[0][0], "fy": K[1][1], "cx": K[2][0], "cy": K[2][1]]
        ])
    }

    /// PLY binário com x,y,z (float), r,g,b (uchar) e n.º de leituras (uint).
    func writePLY(to url: URL) throws {
        var header = "ply\nformat binary_little_endian 1.0\n"
        header += "comment Nuvem LiDAR iPhone - metros, Y para cima - media por voxel de \(voxelSize) m\n"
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

/// Delegate da sessão AR separado do ecrã (corre numa fila própria, fora da thread principal).
final class LiDARSessionHandler: NSObject, ARSessionDelegate {
    let accumulator: PointCloudAccumulator
    var capturing = true                       // alterado apenas na fila do delegate
    var onTrackingMessage: ((String?) -> Void)?
    var onError: ((Error) -> Void)?

    init(accumulator: PointCloudAccumulator) {
        self.accumulator = accumulator
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard capturing else { return }
        accumulator.process(frame)
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let message: String?
        switch camera.trackingState {
        case .normal: message = nil
        case .notAvailable: message = "Localização indisponível"
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: message = "Mova o telemóvel mais devagar"
            case .insufficientFeatures: message = "Pouco detalhe visível — aponte para zonas com textura / mais luz"
            case .initializing: message = "A inicializar — mova lentamente"
            case .relocalizing: message = "A relocalizar — volte a uma zona já captada"
            @unknown default: message = "Localização limitada"
            }
        }
        onTrackingMessage?(message)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        onError?(error)
    }
}
