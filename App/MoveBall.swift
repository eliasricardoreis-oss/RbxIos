import ARKit
import simd

// PS Move "na gambiarra": acha a bolinha acesa na imagem da camera.
// Ciano = um Move, magenta = o outro. So da a POSICAO; giro e botoes vem da mao.
struct MoveBall {
    struct Hit {
        var position: simd_float3    // mundo do ARKit
        var time: Double
    }
    private(set) var hits: [Hit?] = [nil, nil]     // 0 = esquerda, 1 = direita

    static var on: Bool { Cfg.b("move", false) }
    private static let diameter: Float = 0.046     // bolinha do Move, em metros
    private static let step = 3                    // amostra 1 a cada 3 pixels de cor

    func seen(_ h: Int, now: Double) -> Bool { hits[h].map { now - $0.time < 0.35 } ?? false }

    mutating func clear() { hits = [nil, nil] }

    mutating func update(_ frame: ARFrame, now: Double) {
        let image = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(image) == 2 else { return }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(image, 0),
              let colorBase = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return }
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self)
        let color = colorBase.assumingMemoryBound(to: UInt8.self)
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let colorRow = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
        let step = Self.step
        let w = CVPixelBufferGetWidthOfPlane(image, 1) / step
        let h = CVPixelBufferGetHeightOfPlane(image, 1) / step
        let s = Int(Cfg.f("moveSense", 40))        // distancia minima do cinza (128)

        var masks = [[Bool]](repeating: [Bool](repeating: false, count: w * h), count: 2)
        for y in 0..<h {
            for x in 0..<w {
                let cx = x * step, cy = y * step
                let light = luma[cy * 2 * lumaRow + cx * 2]
                if light < 50 || light > 250 { continue }
                let cb = Int(color[cy * colorRow + cx * 2]) - 128
                let cr = Int(color[cy * colorRow + cx * 2 + 1]) - 128
                if cr < -s && cb > s / 3 { masks[0][y * w + x] = true }        // ciano
                else if cr > s && cb > s / 2 { masks[1][y * w + x] = true }    // magenta
            }
        }

        let cyanHand = Cfg.b("moveLeft", false) ? 0 : 1
        let k = frame.camera.intrinsics, pose = frame.camera.transform
        for c in 0..<2 {
            guard let blob = Self.roundBlob(&masks[c], w, h) else { continue }
            // bbox e melhor que area: o meio da bolinha costuma estourar em branco
            let scale = Float(step * 2)
            let pixels = Float(max(blob.width, blob.height)) * scale
            let z = min(max(k[0][0] * Self.diameter / pixels, 0.12), 1.5)
            let px = blob.center * scale
            let cam = simd_float4((px.x - k[2][0]) * z / k[0][0], -(px.y - k[2][1]) * z / k[1][1], -z, 1)
            let world = pose * cam
            var p = simd_float3(world.x, world.y, world.z)
            let hand = c == 0 ? cyanHand : 1 - cyanHand
            if let old = hits[hand], now - old.time < 0.2 {
                // salto pequeno = ruido (suaviza); grande = movimento (segue)
                let d = simd_distance(old.position, p)
                p = old.position + (p - old.position) * min(0.35 + d * 8, 1)
            }
            hits[hand] = Hit(position: p, time: now)
        }
    }

    // maior mancha que parece redonda
    private static func roundBlob(_ mask: inout [Bool], _ w: Int, _ h: Int)
        -> (center: simd_float2, width: Int, height: Int)? {
        var best: (center: simd_float2, width: Int, height: Int)?
        var bestCount = 3
        var stack: [Int] = []
        for start in 0..<(w * h) where mask[start] {
            mask[start] = false
            stack.append(start)
            var count = 0, sx = 0, sy = 0
            var x0 = w, x1 = 0, y0 = h, y1 = 0
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                count += 1; sx += x; sy += y
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && ny >= 0 && nx < w && ny < h && mask[ny * w + nx] {
                    mask[ny * w + nx] = false
                    stack.append(ny * w + nx)
                }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            let aspect = Float(bw) / Float(bh)
            let fill = Float(count) / Float(bw * bh)
            if count > bestCount && aspect > 0.6 && aspect < 1.7 && fill > 0.35 {
                bestCount = count
                best = (simd_float2(Float(sx), Float(sy)) / Float(count), bw, bh)
            }
        }
        return best
    }
}
