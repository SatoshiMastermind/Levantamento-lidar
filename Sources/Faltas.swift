import Foundation

/// O que falta e o que não bate certo, para a planta sair bem à primeira.
extension FinishViewController {

    nonisolated static func podeCompletar(_ f: String) -> Bool {
        f.hasPrefix("V") || f.hasPrefix("M") || f.hasPrefix("Pé-direito") || f.hasPrefix("Nenhuma divisão")
    }

    nonisolated static func faltas(vaos: [VaoMark], marks: [LaserMark], divisoes: [Divisao]) -> [String] {
        func n(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") }
        var out: [String] = []
        let pes = marks.filter { $0.tipo == "pe_direito" }
        let peMax = pes.map { $0.metros }.max()

        for v in vaos where v.categoria != "outro" {
            let largura = v.larguraBosch ?? v.larguraDigitada
            if largura == nil { out.append("\(v.id): falta a largura") }
            if v.alturaDigitada == nil { out.append("\(v.id): falta a altura") }
            if v.categoria == "janela" {
                if v.peitoril == nil { out.append("\(v.id): falta o peitoril") }
                if v.distanciaEsquerda == nil { out.append("\(v.id): falta a distância à esquerda") }
                if v.distanciaDireita == nil { out.append("\(v.id): falta a distância à direita") }
            }
            if v.categoria != "roupeiro" && v.espessuraParede == nil { out.append("\(v.id): falta a espessura da parede") }
            let umaFolha = v.tipo == "1 folha" || v.tipo == "Batente 1 folha"
            if umaFolha && v.ladoPuxador == nil { out.append("\(v.id): falta o lado do puxador") }

            if v.categoria == "porta", let l = largura, v.tipo == "1 folha", l < 0.5 || l > 1.3 {
                out.append("\(v.id): porta com \(n(l)) m, confirmar")
            }
            if let h = v.alturaDigitada, let pe = peMax, (v.peitoril ?? 0) + h > pe + 0.02 {
                out.append("\(v.id): altura passa o pé-direito, confirmar")
            }
            // distâncias + largura devem dar o comprimento da parede medido com o Bosch
            if let l = largura, let e = v.distanciaEsquerda, let d = v.distanciaDireita {
                let soma = e + l + d
                let paredes = marks.filter { $0.tipo == "divisao" && ($0.divisao == nil || v.divisao == nil || $0.divisao == v.divisao) }
                if let m = paredes.min(by: { abs($0.metros - soma) < abs($1.metros - soma) }) {
                    let dif = abs(m.metros - soma)
                    if dif > 0.03 && dif < 0.30 {
                        out.append("\(v.id): soma \(n(soma)) m e \(m.id) mede \(n(m.metros)) m, confirmar")
                    }
                }
            }
        }

        if pes.isEmpty { out.append("Pé-direito sem medida Bosch") }
        for d in Set(pes.compactMap { $0.divisao }) {
            let h = pes.filter { $0.divisao == d }.map { $0.metros }
            if let a = h.min(), let b = h.max(), b - a > 0.03, b - a < 0.10 {
                out.append("Pé-direito (\(d)): \(n(a)) e \(n(b)) m, confirmar")
            }
        }
        for m in marks where m.tipo == "livre" && m.pontaA == nil {
            out.append("\(m.id) · \(n(m.metros)) m: a que se refere?")
        }
        if divisoes.isEmpty { out.append("Nenhuma divisão identificada") }
        return out
    }
}
