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
    private var speed: Float = 0
    mutating func step(_ v: simd_float3, dt: Float) -> simd_float3 {
        guard let old = x, dt < 0.3 else { x = v; speed = 0; return v }
        func alpha(_ cutoff: Float) -> Float { 1 / (1 + 1 / (2 * .pi * cutoff * dt)) }
        speed += (simd_distance(v, old) / dt - speed) * alpha(1)
        let out = old + (v - old) * alpha(3.0 - 2.5 * Cfg.smoothing + 8 * speed)
        x = out
        return out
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
