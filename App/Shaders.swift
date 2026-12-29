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

struct Pass { float4 intrinsics; float4 key; float4 mode; };

// cor da camera (ja linear) na direcao dir = (x/-z, y/-z) da cabeca
static float3 cameraColor(float2 dir, constant Pass &pt,
                          texture2d<float> luma, texture2d<float> chroma) {
    if (pt.mode.w < 0.5) return float3(0);
    float2 uv = float2(pt.intrinsics.z + pt.intrinsics.x * dir.x,
                       pt.intrinsics.w - pt.intrinsics.y * dir.y);
    if (any(uv < 0.0) || any(uv > 1.0)) return float3(0);
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float y = luma.sample(s, uv).r;
    float2 c = chroma.sample(s, uv).rg - 0.5;
    float3 rgb = float3(y + 1.402 * c.y, y - 0.344136 * c.x - 0.714136 * c.y, y + 1.772 * c.x);
    return pow(saturate(rgb), float3(2.2));
}

struct Room { float4x4 camera; float4 opt; };    // opt: planos, desenhar, LiDAR, 3D
struct Plane { float4x4 inverse; float4 info; };  // meia largura, meia altura, tipo

// plano mais perto no raio (mundo); devolve a distancia ou 1000
static float planeHit(float3 o, float3 d, constant Room &room, constant Plane *planes,
                      thread float &type, thread float2 &where) {
    float best = 1000.0;
    int count = int(room.opt.x);
    for (int i = 0; i < count; i++) {
        float4 lo = planes[i].inverse * float4(o, 1.0);
        float4 ld = planes[i].inverse * float4(d, 0.0);
        if (abs(ld.y) < 0.0001) continue;
        float t = -lo.y / ld.y;
        if (t <= 0.05 || t >= best) continue;
        float2 h = float2(lo.x + ld.x * t, lo.z + ld.z * t);
        if (abs(h.x) > planes[i].info.x || abs(h.y) > planes[i].info.y) continue;
        best = t;
        type = planes[i].info.z;
        where = h;
    }
    return best;
}

// profundidade (no eixo da camera) na direcao dir: LiDAR, senao planos, senao 2 m
static float roomDepth(float2 dir, constant Pass &pt, constant Room &room,
                       constant Plane *planes, texture2d<float> depth) {
    if (room.opt.z > 0.5) {
        float2 uv = float2(pt.intrinsics.z + pt.intrinsics.x * dir.x,
                           pt.intrinsics.w - pt.intrinsics.y * dir.y);
        constexpr sampler s(filter::nearest, address::clamp_to_edge);
        float z = depth.sample(s, uv).r;
        if (z > 0.15 && z < 8.0) return z;
    }
    float type = 0.0;
    float2 where = float2(0.0);
    float4 d = room.camera * float4(dir.x, dir.y, -1.0, 0.0);
    float t = planeHit(room.camera[3].xyz, d.xyz, room, planes, type, where);
    return t < 8.0 ? max(t, 0.25) : 2.0;
}

// onde a camera enxerga o que o olho (deslocado eyeX) ve na direcao dir
static float2 eyeDir(float2 dir, float eyeX, constant Pass &pt, constant Room &room,
                     constant Plane *planes, texture2d<float> depth) {
    if (room.opt.w < 0.5) return dir;
    float2 r = dir;
    for (int i = 0; i < 3; i++)
        r = dir + float2(eyeX / roomDepth(r, pt, room, planes, depth), 0.0);
    return r;
}

// grade colorida por cima das superficies detectadas
static float3 drawPlanes(float3 color, float2 dir, float eyeX, constant Room &room,
                         constant Plane *planes) {
    if (room.opt.y < 0.5) return color;
    float type = 0.0;
    float2 where = float2(0.0);
    float4 o = room.camera * float4(eyeX, 0.0, 0.0, 1.0);
    float4 d = room.camera * float4(dir.x, dir.y, -1.0, 0.0);
    if (planeHit(o.xyz, d.xyz, room, planes, type, where) > 8.0) return color;
    float3 tint = float3(0.6, 0.6, 0.6);                        // sem tipo
    if (type > 6.5) tint = float3(1.0, 0.35, 0.0);              // porta
    else if (type > 5.5) tint = float3(0.0, 0.9, 0.9);          // janela
    else if (type > 4.5) tint = float3(1.0, 0.0, 0.8);          // assento
    else if (type > 3.5) tint = float3(1.0, 0.8, 0.0);          // mesa
    else if (type > 2.5) tint = float3(0.6, 0.2, 1.0);          // teto
    else if (type > 1.5) tint = float3(0.0, 1.0, 0.2);          // chao
    else if (type > 0.5) tint = float3(0.1, 0.4, 1.0);          // parede
    float2 cell = abs(fract(where * 4.0) - 0.5);                // linhas a cada 25 cm
    float line = max(cell.x, cell.y) > 0.47 ? 0.75 : 0.12;
    return mix(color, tint, line);
}

// fundo do modo teste
fragment half4 cameraFragment(Out in [[stage_in]], constant Pass &pt [[buffer(0)]],
                              constant float2 &extent [[buffer(1)]],
                              constant Room &scene [[buffer(3)]],
                              constant Plane *planes [[buffer(4)]],
                              constant float &eyeX [[buffer(5)]],
                              texture2d<float> luma [[texture(1)]],
                              texture2d<float> chroma [[texture(2)]],
                              texture2d<float> depth [[texture(3)]]) {
    float2 dir = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0) * extent;
    float amount = pt.mode.x > 0.5 ? 1.0 : pt.mode.z;
    float3 rgb = float3(0.005);
    if (amount > 0.0)
        rgb = mix(rgb, cameraColor(eyeDir(dir, eyeX, pt, scene, planes, depth), pt, luma, chroma), amount);
    rgb = drawPlanes(rgb, dir, eyeX, scene, planes);
    return half4(half3(rgb), 1);
}

fragment half4 gameFragment(Out in [[stage_in]], constant float4 &p [[buffer(0)]],
                            constant float3x3 &warp [[buffer(1)]],
                            constant Pass &pt [[buffer(2)]],
                            constant Room &scene [[buffer(3)]],
                            constant Plane *planes [[buffer(4)]],
                            constant float &eyeX [[buffer(5)]],
                            texture2d<float> depth [[texture(3)]],
                            texture2d_array<half> tex [[texture(0)]],
                            texture2d<float> luma [[texture(1)]],
                            texture2d<float> chroma [[texture(2)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 a = float2(p.w, 1.0);
    float2 q = (in.uv - 0.5) * a * 2.0;
    float r2 = dot(q, q);
    if (p.z > 0.5) q *= 1.0 + 0.22 * r2 + 0.24 * r2 * r2;
    float2 uv = q / a / 2.0;
    float ratio = p.w / (float(tex.get_width()) / float(tex.get_height()));
    uv = uv * (ratio > 1.0 ? float2(ratio, 1.0) : float2(1.0, 1.0 / ratio)) + 0.5;
    // a camera e o quadro de agora: usa o raio antes da reprojecao
    float2 look = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    float3 room = float3(0);
    if (pt.mode.x > 0.5 || pt.mode.z > 0.0)
        room = cameraColor(eyeDir(look, eyeX, pt, scene, planes, depth), pt, luma, chroma);
    float outside = pt.mode.x > 0.5 ? 1.0 : pt.mode.z;
    // reprojecao: o jogo desenha 90 graus (tan 1), gira o raio ate a pose daquele quadro
    float3 ray = warp * float3(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, -1.0);
    if (ray.z > -0.1) return half4(half3(drawPlanes(room * outside, look, eyeX, scene, planes)), 1);
    uv = float2(ray.x, -ray.y) / -ray.z * 0.5 + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0)) return half4(half3(drawPlanes(room * outside, look, eyeX, scene, planes)), 1);
    if (p.y < 0.5) uv.y = 1.0 - uv.y;
    float4 game = float4(tex.sample(s, uv, uint(p.x)));
    float show = 0.0;
    if (pt.mode.x > 2.5) {          // chave de cor
        float d = distance(sqrt(saturate(game.rgb)), pt.key.rgb);
        show = 1.0 - smoothstep(pt.key.a, pt.key.a + 0.05, d);
    } else if (pt.mode.x > 1.5) {   // transparente
        show = 1.0 - pt.mode.y;
    } else if (pt.mode.x > 0.5) {   // alfa do jogo
        show = 1.0 - saturate(game.a);
    }
    show = max(show, pt.mode.z);
    return half4(half3(drawPlanes(mix(game.rgb, room, show), look, eyeX, scene, planes)), 1);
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
