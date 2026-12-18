import Foundation
import UIKit
import ARKit
import RealityKit
import Metal

/// Malha "estilo Twindo": quadrícula ciano projetada sobre as superfícies captadas (paredes, chão,
/// teto, móveis), alinhada ao mundo, para se ver em tempo real o que já está levantado.
final class MeshOverlay {

    let root = AnchorEntity(world: .zero)
    private var entities: [UUID: ModelEntity] = [:]
    private var lastFaceCount: [UUID: Int] = [:]
    private var material: UnlitMaterial
    static let cell: Float = 0.15          // lado de cada quadrado da grelha (m)

    init() {
        material = UnlitMaterial(color: UIColor.systemTeal.withAlphaComponent(0.4))
        if let tex = Self.gridTexture() {
            let desc = MTLSamplerDescriptor()
            desc.sAddressMode = .repeat
            desc.tAddressMode = .repeat
            desc.minFilter = .linear
            desc.magFilter = .linear
            desc.mipFilter = .linear
            var m = UnlitMaterial()
            m.color = .init(tint: .white, texture: .init(tex, sampler: .init(desc)))
            m.blending = .transparent(opacity: 0.6)
            material = m
        } else {
            material.blending = .transparent(opacity: 0.35)
        }
    }

    /// Textura de um quadrado da grelha: fundo ciano escuro e bordo ciano claro.
    private static func gridTexture() -> TextureResource? {
        let n = 128
        let size = CGSize(width: n, height: n)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.05, green: 0.30, blue: 0.38, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.45, green: 0.95, blue: 1.0, alpha: 1).setFill()
            let w: CGFloat = 4
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: w))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: size.height))
        }
        guard let cg = img.cgImage else { return nil }
        return try? TextureResource.generate(from: cg, options: .init(semantic: .color))
    }

    /// Atualiza (na thread principal) até `maxPerCall` blocos de malha que mudaram.
    func update(_ anchors: [ARMeshAnchor], maxPerCall: Int = 8) {
        var done = 0
        for anchor in anchors {
            let faces = anchor.geometry.faces.count
            if lastFaceCount[anchor.identifier] == faces, let e = entities[anchor.identifier] {
                e.transform = Transform(matrix: anchor.transform)
                continue
            }
            guard done < maxPerCall else { continue }
            done += 1
            lastFaceCount[anchor.identifier] = faces
            guard let mesh = Self.makeMesh(anchor) else { continue }
            if let e = entities[anchor.identifier] {
                e.model = ModelComponent(mesh: mesh, materials: [material])
                e.transform = Transform(matrix: anchor.transform)
            } else {
                let e = ModelEntity(mesh: mesh, materials: [material])
                e.transform = Transform(matrix: anchor.transform)
                root.addChild(e)
                entities[anchor.identifier] = e
            }
        }
    }

    /// Cada triângulo recebe coordenadas de textura a partir da sua posição no MUNDO, projetadas no plano
    /// mais próximo da face (chão/teto → XZ, paredes → XY ou ZY). Assim a grelha fica contínua entre blocos.
    private static func makeMesh(_ anchor: ARMeshAnchor) -> MeshResource? {
        let g = anchor.geometry
        let verts = g.vertices
        let vbase = verts.buffer.contents()
        var local: [SIMD3<Float>] = []
        local.reserveCapacity(verts.count)
        for i in 0..<verts.count {
            let p = vbase.advanced(by: verts.offset + i * verts.stride).assumingMemoryBound(to: Float.self)
            local.append(SIMD3<Float>(p[0], p[1], p[2]))
        }
        let T = anchor.transform
        let world: [SIMD3<Float>] = local.map {
            let w = T * SIMD4<Float>($0.x, $0.y, $0.z, 1)
            return SIMD3<Float>(w.x, w.y, w.z)
        }

        let faces = g.faces
        let fbase = faces.buffer.contents()
        guard faces.indexCountPerPrimitive == 3, faces.count > 0 else { return nil }
        var positions: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(faces.count * 3)
        uvs.reserveCapacity(faces.count * 3)
        indices.reserveCapacity(faces.count * 3)
        let inv: Float = 1 / cell

        for f in 0..<faces.count {
            var idx = [Int](repeating: 0, count: 3)
            for j in 0..<3 {
                let off = (f * 3 + j) * faces.bytesPerIndex
                if faces.bytesPerIndex == 4 {
                    idx[j] = Int(fbase.advanced(by: off).assumingMemoryBound(to: UInt32.self).pointee)
                } else {
                    idx[j] = Int(fbase.advanced(by: off).assumingMemoryBound(to: UInt16.self).pointee)
                }
            }
            let a = world[idx[0]], b = world[idx[1]], c = world[idx[2]]
            let n = simd_cross(b - a, c - a)
            let ax = abs(n.x), ay = abs(n.y), az = abs(n.z)
            for j in 0..<3 {
                let w = world[idx[j]]
                var uv: SIMD2<Float>
                if ay >= ax && ay >= az {
                    uv = SIMD2<Float>(w.x, w.z)          // chão / teto
                } else if ax >= az {
                    uv = SIMD2<Float>(w.z, w.y)          // parede virada para X
                } else {
                    uv = SIMD2<Float>(w.x, w.y)          // parede virada para Z
                }
                uv *= inv
                positions.append(local[idx[j]])
                uvs.append(uv)
                indices.append(UInt32(positions.count - 1))
            }
        }

        var d = MeshDescriptor(name: "malha")
        d.positions = MeshBuffers.Positions(positions)
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        d.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [d])
    }
}
