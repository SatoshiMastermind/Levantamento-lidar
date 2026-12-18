import Foundation
import UIKit
import ARKit
import RealityKit

/// Desenha por cima da câmara a malha LiDAR, colorida por tipo de superfície
/// (paredes, chão, teto, portas, janelas, mobiliário), para se ver o que já está captado.
final class MeshOverlay {

    let root = AnchorEntity(world: .zero)
    private var entities: [UUID: ModelEntity] = [:]
    private var lastFaceCount: [UUID: Int] = [:]
    private var materials: [Int: UnlitMaterial] = [:]

    static let palette: [(Int, UIColor, String)] = [
        (ARMeshClassification.wall.rawValue, UIColor(red: 0.20, green: 0.55, blue: 1.00, alpha: 1), "Parede"),
        (ARMeshClassification.floor.rawValue, UIColor(red: 0.20, green: 0.85, blue: 0.40, alpha: 1), "Chão"),
        (ARMeshClassification.ceiling.rawValue, UIColor(white: 0.85, alpha: 1), "Teto"),
        (ARMeshClassification.door.rawValue, UIColor(red: 1.00, green: 0.55, blue: 0.10, alpha: 1), "Porta"),
        (ARMeshClassification.window.rawValue, UIColor(red: 0.10, green: 0.90, blue: 0.95, alpha: 1), "Janela"),
        (ARMeshClassification.table.rawValue, UIColor(red: 1.00, green: 0.85, blue: 0.10, alpha: 1), "Mesa"),
        (ARMeshClassification.seat.rawValue, UIColor(red: 1.00, green: 0.85, blue: 0.10, alpha: 1), "Assento"),
        (ARMeshClassification.none.rawValue, UIColor(white: 1.0, alpha: 1), "Outro")
    ]

    init() {
        for (raw, color, _) in Self.palette {
            var m = UnlitMaterial(color: color)
            m.blending = .transparent(opacity: 0.38)
            materials[raw] = m
        }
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
            guard let (mesh, mats) = Self.makeMesh(anchor.geometry, materials: materials) else { continue }
            if let e = entities[anchor.identifier] {
                e.model = ModelComponent(mesh: mesh, materials: mats)
                e.transform = Transform(matrix: anchor.transform)
            } else {
                let e = ModelEntity(mesh: mesh, materials: mats)
                e.transform = Transform(matrix: anchor.transform)
                root.addChild(e)
                entities[anchor.identifier] = e
            }
        }
    }

    private static func makeMesh(_ g: ARMeshGeometry, materials: [Int: UnlitMaterial]) -> (MeshResource, [Material])? {
        let verts = g.vertices
        let vbase = verts.buffer.contents()
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(verts.count)
        for i in 0..<verts.count {
            let p = vbase.advanced(by: verts.offset + i * verts.stride).assumingMemoryBound(to: Float.self)
            positions.append(SIMD3<Float>(p[0], p[1], p[2]))
        }

        let faces = g.faces
        let fbase = faces.buffer.contents()
        let per = faces.indexCountPerPrimitive
        guard per == 3 else { return nil }
        var byClass: [Int: [UInt32]] = [:]
        let cls = g.classification
        let cbase = cls?.buffer.contents()
        for i in 0..<faces.count {
            var c = 0
            if let cls, let cbase, i < cls.count {
                c = Int(cbase.advanced(by: cls.offset + i * cls.stride).assumingMemoryBound(to: UInt8.self).pointee)
            }
            if materials[c] == nil { c = ARMeshClassification.none.rawValue }
            for j in 0..<3 {
                let off = (i * 3 + j) * faces.bytesPerIndex
                let idx: UInt32 = faces.bytesPerIndex == 4
                    ? fbase.advanced(by: off).assumingMemoryBound(to: UInt32.self).pointee
                    : UInt32(fbase.advanced(by: off).assumingMemoryBound(to: UInt16.self).pointee)
                byClass[c, default: []].append(idx)
            }
        }
        guard !byClass.isEmpty else { return nil }

        var descriptors: [MeshDescriptor] = []
        var mats: [Material] = []
        for (i, (c, indices)) in byClass.sorted(by: { $0.key < $1.key }).enumerated() {
            var d = MeshDescriptor(name: "c\(c)")
            d.positions = MeshBuffers.Positions(positions)
            d.primitives = .triangles(indices)
            d.materials = .allFaces(UInt32(i))
            descriptors.append(d)
            mats.append(materials[c] ?? UnlitMaterial(color: .white))
        }
        guard let mesh = try? MeshResource.generate(from: descriptors) else { return nil }
        return (mesh, mats)
    }
}
