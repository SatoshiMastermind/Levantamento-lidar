import Foundation
import RoomPlan
import ARKit
import simd

struct ExportResult {
    let folder: URL
    let files: [URL]
    let zip: URL?
    let summary: String

    /// O que vai para a folha de partilha: o ZIP com tudo + o PDF para ver logo.
    var shareItems: [URL] {
        var items: [URL] = []
        if let zip { items.append(zip) } else { items.append(contentsOf: files) }
        if zip != nil, let pdf = files.first(where: { $0.pathExtension == "pdf" }) { items.append(pdf) }
        return items
    }
}

enum SurveyFolders {
    /// Cria Documentos/<prefixo>_AAAA-MM-DD_HHmm (visível na app Ficheiros).
    static func newFolder(prefix: String) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "pt_PT")
        fmt.dateFormat = "yyyy-MM-dd_HHmm"
        var folder = docs.appendingPathComponent("\(prefix)_\(fmt.string(from: Date()))", isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = docs.appendingPathComponent("\(prefix)_\(fmt.string(from: Date()))_\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Comprime a pasta num .zip (via NSFileCoordinator, sem bibliotecas externas).
    static func zip(_ folder: URL) throws -> URL {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(folder.lastPathComponent + ".zip")
        try? FileManager.default.removeItem(at: dest)
        var coordError: NSError?
        var innerError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordError) { zipped in
            do { try FileManager.default.copyItem(at: zipped, to: dest) } catch { innerError = error }
        }
        if let e = coordError { throw e }
        if let e = innerError { throw e }
        return dest
    }
}

enum SurveyExporter {

    static func export(rooms: [CapturedRoom], meshAnchors: [ARMeshAnchor]) async throws -> ExportResult {
        let folder = try SurveyFolders.newFolder(prefix: "Planta")
        var files: [URL] = []
        var notes: [String] = []

        // 1) Juntar divisões num modelo global (iOS 17+). Se falhar, usa as divisões tal como foram
        //    captadas — estão no mesmo sistema de coordenadas porque a sessão AR foi contínua.
        var structure: CapturedStructure? = nil
        if rooms.count > 1 {
            do {
                let builder = StructureBuilder(options: [.beautifyObjects])
                structure = try await builder.capturedStructure(from: rooms)
            } catch {
                notes.append("Junção automática falhou (\(error.localizedDescription)); usadas as divisões em bruto.")
            }
        }

        let plan: PlanModel
        if let s = structure {
            plan = PlanBuilder.build(walls: s.walls, doors: s.doors, windows: s.windows,
                                     openings: s.openings, objects: s.objects, rooms: s.rooms)
        } else {
            plan = PlanBuilder.build(walls: rooms.flatMap { $0.walls },
                                     doors: rooms.flatMap { $0.doors },
                                     windows: rooms.flatMap { $0.windows },
                                     openings: rooms.flatMap { $0.openings },
                                     objects: rooms.flatMap { $0.objects },
                                     rooms: rooms)
        }

        // 2) Planta DXF
        let dxf = folder.appendingPathComponent("planta.dxf")
        try DXFWriter.write(plan, to: dxf)
        files.append(dxf)

        // 3) Planta PDF com IDs das paredes
        let pdf = folder.appendingPathComponent("planta.pdf")
        do {
            try PDFPlanWriter.write(plan, title: folder.lastPathComponent, to: pdf)
            files.append(pdf)
        } catch { notes.append("PDF não gerado: \(error.localizedDescription)") }

        // 4) Dados: planta simplificada + dados completos do RoomPlan
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let planJSON = folder.appendingPathComponent("planta.json")
        try enc.encode(plan).write(to: planJSON)
        files.append(planJSON)

        let roomsJSON = folder.appendingPathComponent("divisoes_roomplan.json")
        do {
            try enc.encode(rooms).write(to: roomsJSON)
            files.append(roomsJSON)
        } catch { notes.append("JSON RoomPlan não gerado: \(error.localizedDescription)") }

        // 5) Modelo 3D paramétrico (USDZ)
        let usdz = folder.appendingPathComponent("modelo.usdz")
        do {
            if let s = structure {
                try s.export(to: usdz)
                files.append(usdz)
            } else if rooms.count == 1 {
                try rooms[0].export(to: usdz, exportOptions: .parametric)
                files.append(usdz)
            }
        } catch { notes.append("USDZ não gerado: \(error.localizedDescription)") }

        // 6) Malha LiDAR completa com classificação (OBJ)
        if !meshAnchors.isEmpty {
            let obj = folder.appendingPathComponent("malha_lidar.obj")
            do {
                try MeshOBJWriter.write(meshAnchors, to: obj)
                files.append(obj)
            } catch { notes.append("Malha não gerada: \(error.localizedDescription)") }
        }

        if !notes.isEmpty {
            let txt = folder.appendingPathComponent("notas.txt")
            try? notes.joined(separator: "\n").write(to: txt, atomically: true, encoding: .utf8)
            files.append(txt)
        }

        let summary = "\(plan.divisoes.count) divisões • \(plan.paredes.count) paredes • \(plan.portas.count) portas • \(plan.janelas.count) janelas"
        let zip = try? SurveyFolders.zip(folder)
        return ExportResult(folder: folder, files: files, zip: zip, summary: summary)
    }
}

// MARK: - OBJ da malha LiDAR, agrupada pela classificação do iPhone

enum MeshOBJWriter {

    static func className(_ raw: UInt8) -> String {
        switch ARMeshClassification(rawValue: Int(raw)) {
        case .wall: return "parede"
        case .floor: return "chao"
        case .ceiling: return "teto"
        case .table: return "mesa"
        case .seat: return "assento"
        case .window: return "janela"
        case .door: return "porta"
        default: return "outro"
        }
    }

    static func write(_ anchors: [ARMeshAnchor], to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        handle.write("# Malha LiDAR (metros, Y para cima). Grupos por classificacao ARKit.\n".data(using: .utf8)!)
        var base = 1
        for anchor in anchors {
            let geo = anchor.geometry
            let verts = geo.vertices
            let faces = geo.faces
            var out = ""
            out.reserveCapacity(verts.count * 40 + faces.count * 30)

            let vbase = verts.buffer.contents()
            for i in 0..<verts.count {
                let p = vbase.advanced(by: verts.offset + i * verts.stride).assumingMemoryBound(to: Float.self)
                let w = anchor.transform * SIMD4<Float>(p[0], p[1], p[2], 1)
                out += String(format: "v %.4f %.4f %.4f\n", Double(w.x), Double(w.y), Double(w.z))
            }

            // classificação por face (se disponível)
            var faceClass: [UInt8] = Array(repeating: 0, count: faces.count)
            if let cls = geo.classification {
                let cbase = cls.buffer.contents()
                for i in 0..<min(cls.count, faces.count) {
                    faceClass[i] = cbase.advanced(by: cls.offset + i * cls.stride).assumingMemoryBound(to: UInt8.self).pointee
                }
            }

            let fbase = faces.buffer.contents()
            let per = faces.indexCountPerPrimitive
            var byClass: [UInt8: [Int]] = [:]
            for i in 0..<faces.count { byClass[faceClass[i], default: []].append(i) }
            for (cls, list) in byClass.sorted(by: { $0.key < $1.key }) {
                out += "g \(className(cls))\n"
                for i in list {
                    var idx: [String] = []
                    for j in 0..<per {
                        let off = (i * per + j) * faces.bytesPerIndex
                        let value: Int
                        if faces.bytesPerIndex == 4 {
                            value = Int(fbase.advanced(by: off).assumingMemoryBound(to: UInt32.self).pointee)
                        } else {
                            value = Int(fbase.advanced(by: off).assumingMemoryBound(to: UInt16.self).pointee)
                        }
                        idx.append(String(value + base))
                    }
                    out += "f " + idx.joined(separator: " ") + "\n"
                }
            }
            base += verts.count
            handle.write(out.data(using: .utf8)!)
        }
    }
}
