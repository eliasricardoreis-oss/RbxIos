import Metal
import SceneKit

// Os shaders sao compilados no aparelho: o build nao precisa do Metal Toolchain.
let shaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct In { float4 position [[attribute(0)]]; };
struct Out { float4 position [[position]]; float2 uv; };

vertex Out lensVertex(In in [[stage_in]]) {
    Out o;
    o.position = in.position;
    o.uv = float2((in.position.x + 1.0) * 0.5, 1.0 - (in.position.y + 1.0) * 0.5);
    return o;
}

// pre-distorcao em barril para compensar as lentes do Cardboard
fragment half4 lensFragment(Out in [[stage_in]],
                            texture2d<half> colorSampler [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float aspect = float(colorSampler.get_width()) / float(colorSampler.get_height());
    float2 p = (in.uv - 0.5) * float2(aspect, 1.0) * 2.0;
    float r2 = dot(p, p);
    float2 q = p * (1.0 + 0.22 * r2 + 0.24 * r2 * r2);
    float2 uv = q / float2(aspect, 1.0) / 2.0 + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0)) return half4(0, 0, 0, 1);
    return colorSampler.sample(s, uv);
}

// imagem do jogo: um triangulo por olho; p = (camada, origem no topo, lente, aspecto da vista)
vertex Out gameVertex(uint id [[vertex_id]]) {
    float2 c = float2((id << 1) & 2, id & 2);
    Out o;
    o.position = float4(c * 2.0 - 1.0, 0, 1);
    o.uv = float2(c.x, 1.0 - c.y);
    return o;
}

fragment half4 gameFragment(Out in [[stage_in]], constant float4 &p [[buffer(0)]],
                            constant float3x3 &warp [[buffer(1)]],
                            texture2d_array<half> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 a = float2(p.w, 1.0);
    float2 q = (in.uv - 0.5) * a * 2.0;
    float r2 = dot(q, q);
    if (p.z > 0.5) q *= 1.0 + 0.22 * r2 + 0.24 * r2 * r2;
    float2 uv = q / a / 2.0;
    float ratio = p.w / (float(tex.get_width()) / float(tex.get_height()));
    uv = uv * (ratio > 1.0 ? float2(ratio, 1.0) : float2(1.0, 1.0 / ratio)) + 0.5;
    // reprojecao: o jogo desenha 90 graus (tan 1), gira o raio ate a pose daquele quadro
    float3 ray = warp * float3(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, -1.0);
    if (ray.z > -0.1) return half4(0, 0, 0, 1);
    uv = float2(ray.x, -ray.y) / -ray.z * 0.5 + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0)) return half4(0, 0, 0, 1);
    if (p.y < 0.5) uv.y = 1.0 - uv.y;
    return half4(tex.sample(s, uv, uint(p.x)).rgb, 1);
}
"""#

func makeShaderLibrary(_ device: MTLDevice) -> MTLLibrary? {
    do { return try device.makeLibrary(source: shaderSource, options: nil) }
    catch { NSLog("shader: \(error)"); return nil }
}

// entrega a biblioteca ao SCNTechnique; se o iOS nao aceitar, o teste fica sem lente
func lensTechnique(_ dictionary: [String: Any]) -> SCNTechnique? {
    guard let device = MTLCreateSystemDefaultDevice(), let lib = makeShaderLibrary(device),
          let technique = SCNTechnique(dictionary: dictionary),
          technique.responds(to: NSSelectorFromString("setLibrary:")) else { return nil }
    technique.setValue(lib, forKey: "library")
    return technique
}
