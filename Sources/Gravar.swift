import Foundation
import ARKit

/// Grava todos os ficheiros de um levantamento (no fim da medição ou ao recuperar um interrompido).
enum GravarLevantamento {
    static func gravar(handler: LiDARSessionHandler, folder: URL, transforms: [UUID: simd_float4x4], nome: String,
                       tipoEspaco: String, checklist: [String: Bool], notasGerais: String,
                       loopClosed: Bool, recuperado: Bool) -> ExportResult {
            handler.applyFinalAnchors(transforms)
            let cloud = handler.cloud
            var files: [URL] = []
            var notes: [String] = []
            var report: AnchoredCloud.DriftReport?

            let ply = folder.appendingPathComponent("nuvem_lidar.ply")
            do { report = try cloud.finalize(transforms: transforms, writePLYTo: ply, keyframesTo: folder); files.append(ply) }
            catch { notes.append("PLY: \(error.localizedDescription)") }

            let las = folder.appendingPathComponent("nuvem_CAD.las")
            if FileManager.default.fileExists(atPath: las.path) { files.append(las) }
            if let cad = cloud.lastCAD, let tpl = Bundle.main.url(forResource: "visualizador", withExtension: "html") {
                let html = folder.appendingPathComponent("nuvem_3D.html")
                var bosch: [String] = []
                for m in handler.marks where m.tipo != "anulada" { bosch.append("\(m.id) " + String(format: "%.3f", m.metros).replacingOccurrences(of: ".", with: ",")) }
                let df = DateFormatter(); df.locale = Locale(identifier: "pt_PT"); df.dateFormat = "dd/MM/yyyy HH:mm"
                let titulo = "Nuvem 3D — \(nome.isEmpty ? folder.lastPathComponent : nome)"
                let sub = "\(formatCount(cad.0.count)) pontos · \(df.string(from: Date())) · metros · mesmas coordenadas do nuvem_CAD.las"
                do {
                    try AnchoredCloud.writeViewer(cad.0, cad.1, template: tpl, titulo: titulo, subtitulo: sub,
                                                  bosch: bosch.isEmpty ? "Sem medidas Bosch." : bosch.joined(separator: " · "),
                                                  
                                                  medidas: cloud.boschForViewer(handler.marks.filter { $0.tipo != "anulada" }, transforms: transforms), to: html)
                    files.append(html)
                } catch { notes.append("Visualizador: \(error.localizedDescription)") }
                cloud.lastCAD = nil
            }
            if let report {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent("deriva.json")
                if (try? enc.encode(report).write(to: url)) != nil { files.append(url) }
            }
            if !handler.vaos.isEmpty {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent("vaos.json")
                if (try? enc.encode(handler.vaos).write(to: url)) != nil { files.append(url) }
            }
            if !handler.marks.isEmpty {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent("medidas_bosch.json")
                if (try? enc.encode(handler.marks).write(to: url)) != nil { files.append(url) }
            }
            func gravar<T: Encodable>(_ valor: T, _ nomeFicheiro: String) {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = folder.appendingPathComponent(nomeFicheiro)
                if (try? enc.encode(valor).write(to: url)) != nil { files.append(url) }
            }
            if !handler.divisoes.isEmpty { gravar(handler.divisoes, "divisoes.json") }
            if !handler.notas.isEmpty { gravar(handler.notas, "notas.json") }
            gravar(checklist, "lista_final.json")
            gravar(FinishViewController.faltas(vaos: handler.vaos, marks: handler.marks, divisoes: handler.divisoes), "faltas.json")
            if !notasGerais.isEmpty {
                let url = folder.appendingPathComponent("notas_gerais.txt")
                if (try? notasGerais.write(to: url, atomically: true, encoding: .utf8)) != nil { files.append(url) }
            }
            if !nome.isEmpty {
                let url = folder.appendingPathComponent("projeto.txt")
                if (try? nome.write(to: url, atomically: true, encoding: .utf8)) != nil { files.append(url) }
            }
            let poses = folder.appendingPathComponent("fotos/poses.json")
            if (try? cloud.writePhotoIndex(to: poses)) != nil { files.append(poses) }

            var medidas: [String] = []
            for m in handler.marks {
                let extra: String = m.vao ?? ""
                medidas.append("\(m.id)=\(m.metros) [\(m.tipo) \(extra)]")
            }
            let medidasTxt: String = medidas.joined(separator: ", ")
            var vs: [String] = []
            for v in handler.vaos {
                let dob: String = v.dobradica ?? "-"
                let ab: String = v.abre ?? "-"
                vs.append("\(v.id) \(v.categoria) \(v.tipo) dob=\(dob) abre=\(ab)")
            }
            let vaosTxt: String = vs.joined(separator: "; ")
            let info = """
            Levantamento em nuvem - LiDAR iPhone (v5.3, zonas por fechar no ecra, captura leve, gravacao durante a medicao, aviso de posicao perdida, nome da divisao primeiro, cada medida identificada, aviso de ponto fora da parede, altura, peitoril, distancias e espessura, lado do puxador, faltas e incoerencias no fim, percurso guiado, desfazer, completar no fim, valor do medidor em grande com anular, um ponto por vao, altura digitada, notas gerais, divisoes, pe-direito, notas, elementos, posicao dos vaos a parede de referencia, nome do projeto, pontos ancorados, medidas Bosch nas paredes, mapa leve, vaos marcados, nuvem ancorada, profundidade 0,5-3,5 m, calibracao +1,7 cm por superficie, repassagens nao gravadas)
            Tipo de espaco: \(tipoEspaco)
            Medidas Bosch registadas: \(medidasTxt)
            Vaos marcados: \(vaosTxt)
            Pontos (voxels de \(cloud.outputVoxel) m): \(cloud.stats.points)
            Leituras de profundidade integradas: \(cloud.stats.frames)
            Leituras ignoradas por repassagem: \(cloud.stats.skippedFrames)
            Ancoras (keyframes): \(cloud.stats.keyframes)
            Volta fechada no ponto inicial: \(loopClosed ? "sim" : "nao")
            Deslocacao das ancoras media / maxima: \(report.map { "\($0.correcaoMediaCm) / \($0.correcaoMaximaCm) cm" } ?? "-") 
            Fotografias de referencia: \(cloud.stats.photos)
            \(recuperado ? "RECUPERADO de um levantamento interrompido (o fim pode faltar)." : "")
            Coordenadas em metros, eixo Y vertical (gravidade).
            norte.json: direcao do norte na planta (bussola do iPhone, precisao tipica +-10 graus, a confirmar).
            nuvem_3D.html: visualizador 3D com medicao (abre no browser, sem internet).
            nuvem_CAD.las: para ZWCAD/AutoCAD (Inserir > Nuvem de pontos). Metros, Z para cima, chao em Z=0, paredes alinhadas com X/Y.
            \(notes.joined(separator: "\n"))
            """
            let infoURL = folder.appendingPathComponent("info.txt")
            try? info.write(to: infoURL, atomically: true, encoding: .utf8)
            files.append(infoURL)

            try? FileManager.default.removeItem(at: folder.appendingPathComponent(LiDARSessionHandler.nomeRascunho))
            let zip = try? SurveyFolders.zip(folder)
            let summary = "\(formatCount(cloud.stats.points)) pontos gravados"
            let result = ExportResult(folder: folder, files: files, zip: zip, summary: summary)

            return result
    }
}
