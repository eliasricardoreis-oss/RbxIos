import simd
import CoreVideo

// poses recentes da cabeca, para reprojetar o quadro do jogo na pose atual
enum Head {
    static var tag: UInt64 = 0
    static var current = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    static var ring = [simd_quatf](repeating: current, count: 256)
    static func push(_ q: simd_quatf) {
        tag += 1
        current = q
        ring[Int(tag % 256)] = q
        kl_ovrp_set_head_pose_tag(tag)
    }
    // leva uma direcao da pose atual para a pose em que o quadro foi desenhado
    static func warp(from t: UInt64) -> simd_float3x3 {
        if t == 0 || t > tag || tag - t > 200 { return matrix_identity_float3x3 }
        return simd_float3x3(ring[Int(t % 256)].inverse * current)
    }
}

// filtro One Euro: segura o tremor parado e quase nao atrasa em movimento rapido
struct OneEuro {
    private var x: simd_float3?
    private var velocity = simd_float3(0, 0, 0)
    mutating func step(_ v: simd_float3, dt: Float) -> simd_float3 {
        guard let old = x, dt < 0.3 else { x = v; velocity = .zero; return v }
        func alpha(_ cutoff: Float) -> Float { 1 / (1 + 1 / (2 * .pi * cutoff * dt)) }
        // media do vetor (nao do modulo): o tremor se cancela e a mao parada fica firme
        velocity += ((v - old) / dt - velocity) * alpha(1)
        let speed = simd_length(velocity)
        let out = old + (v - old) * alpha(3.0 - 2.5 * Cfg.smoothing + 8 * speed)
        x = out
        return out
    }
}

// dedo nao estica nem encolhe: segura o comprimento de cada osso
struct Skeleton {
    private static let bones = [(1, 2), (2, 3), (3, 4), (5, 6), (6, 7), (7, 8), (9, 10), (10, 11),
                                (11, 12), (13, 14), (14, 15), (15, 16), (17, 18), (18, 19), (19, 20)]
    private var length = [Float](repeating: 0, count: 15)

    mutating func fix(_ points: inout [simd_float3?]) {
        let raw = points
        for (i, (a, b)) in Self.bones.enumerated() {
            guard let from = raw[a], let to = raw[b], let base = points[a] else { continue }
            let d = to - from
            let r = simd_length(d)
            if r < 0.005 || r > 0.09 { continue }
            if length[i] == 0 { length[i] = r }
            points[b] = base + d / r * simd_clamp(r, length[i] * 0.85, length[i] * 1.15)
            length[i] += (r - length[i]) * 0.03
        }
    }
}

// profundidade do LiDAR (metros): mediana de 3x3 em volta do ponto, ignora buracos
func lidarDepth(_ map: CVPixelBuffer, _ p: simd_float2, _ image: CGSize) -> Float? {
    CVPixelBufferLockBaseAddress(map, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
    let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
    let x = Int(p.x / Float(image.width) * Float(w)), y = Int(p.y / Float(image.height) * Float(h))
    guard x >= 1, y >= 1, x < w - 1, y < h - 1, let base = CVPixelBufferGetBaseAddress(map) else { return nil }
    let row = CVPixelBufferGetBytesPerRow(map)
    var values: [Float] = []
    for dy in -1...1 {
        let line = base.advanced(by: (y + dy) * row).assumingMemoryBound(to: Float32.self)
        for dx in -1...1 where line[x + dx] > 0.1 && line[x + dx] < 1.2 { values.append(line[x + dx]) }
    }
    if values.count < 3 { return nil }
    return values.sorted()[values.count / 2]
}
