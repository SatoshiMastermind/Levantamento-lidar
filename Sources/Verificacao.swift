import Foundation
import simd

/// Deteta um ponto marcado num objeto (ecrã, móvel) em vez de na parede.
enum VerificacaoPonto {
    /// Uma parede continua acima das portas (1,85–2,25 m do chão). Se na vertical do ponto não há nada
    /// a essa altura, mas há uma superfície atrás ou à frente, o ponto não está na parede.
    /// Testado no levantamento de 28/12: assinala a janela marcada num monitor e aceita portas e quadro.
    static func foraDaParede(_ p: SIMD3<Float>, camara: SIMD3<Float>, nuvem: [SIMD3<Float>]) -> Bool {
        guard nuvem.count > 2000 else { return false }
        // chão: percentil 2 das alturas (amostra)
        var ys: [Float] = []
        for i in stride(from: 0, to: nuvem.count, by: max(1, nuvem.count / 8000)) { ys.append(nuvem[i].y) }
        ys.sort()
        let chao = ys[ys.count / 50]
        var h = SIMD2<Float>(p.x - camara.x, p.z - camara.z)
        guard simd_length(h) > 0.05 else { return false }
        h = simd_normalize(h)
        let centro = SIMD2<Float>(p.x, p.z)
        let minimo: Float = chao + 1.85
        let maximo: Float = chao + 2.25
        var alto: [SIMD2<Float>] = []
        for q in nuvem where q.y > minimo && q.y < maximo {
            let dx: Float = abs(q.x - p.x)
            let dz: Float = abs(q.z - p.z)
            if dx < 1.7 && dz < 1.7 { alto.append(SIMD2<Float>(q.x, q.z)) }
        }
        func conta(_ alvo: SIMD2<Float>) -> Int {
            var n = 0
            for q in alto where simd_distance_squared(q, alvo) < 0.01 { n += 1 }
            return n
        }
        if conta(centro) >= 8 { return false }
        for k in 2...15 {
            let t = Float(k) * 0.1
            if conta(centro + h * t) >= 8 || conta(centro - h * t) >= 8 { return true }
        }
        return false
    }
}
