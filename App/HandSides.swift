import simd

// Qual mao e qual. O palpite do detector sozinho erra, entao juntamos 3 pistas.
// Resultado: +1 = com certeza direita, -1 = com certeza esquerda.
enum HandSides {
    static func evidence(_ s: HandSample, other: HandSample?, imageWidth: Float) -> Float {
        // 1. o que o detector achou
        var sum: Float = s.right ? 0.6 : -0.6
        var weight: Float = 0.6

        // 2. forma 3D: o polegar fica do lado da palma, e isso so fecha para uma das maos
        if let w = s.world {
            let normal = simd_cross(w[5] - w[0], w[17] - w[0])
            let palm = simd_length(w[9] - w[0])
            if simd_length(normal) > 1e-6 && palm > 0.02 {
                let thumb = (w[2] + w[3] + w[4]) / 3 - w[0]
                let lean = simd_dot(thumb, simd_normalize(normal)) / palm
                let sure = min(abs(lean) / 0.3, 1) * 1.2
                sum += lean > 0 ? sure : -sure
                weight += sure
            }
        }

        // 3. posicao: a camera esta na cabeca, a mao direita costuma estar a direita
        if let m = s.middle {
            if let o = other?.middle {
                if abs(m.x - o.x) > 1.2 * max(s.palm, other?.palm ?? 0) {
                    sum += m.x > o.x ? 1 : -1
                    weight += 1
                }
            } else {
                sum += simd_clamp((m.x / imageWidth - 0.5) * 2, -1, 1) * 0.3
                weight += 0.3
            }
        }
        let value = sum / weight
        return Cfg.b("swapHands", false) ? -value : value
    }
}
