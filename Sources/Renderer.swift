import AppKit
import Metal
import QuartzCore

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms { float2 origin; float2 size; float scale; float pad; float4 clear; };
struct FlakeIn { float2 pos; float r; float alpha; float soft; float behind; };
struct FlakeOut { float4 pos [[position]]; float2 uv; float r; float alpha; float soft; float2 world; float behind; };

static float4 toClip(float2 p, constant Uniforms& u) {
    float2 q = (p - u.origin) / u.size;
    return float4(q.x * 2 - 1, 1 - q.y * 2, 0, 1);
}

vertex FlakeOut flakeV(uint v [[vertex_id]], uint i [[instance_id]],
                       const device FlakeIn* f [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    float2 c = float2(v & 1, v >> 1) * 2 - 1;
    float half_ = f[i].r + 2;
    FlakeOut o;
    o.pos = toClip(f[i].pos + c * half_, u);
    o.uv = c * half_; o.r = f[i].r; o.alpha = f[i].alpha; o.soft = f[i].soft;
    o.world = f[i].pos + c * half_; o.behind = f[i].behind;
    return o;
}

// Evenly tinted a cool off-white, so flakes read as soft specks over white windows too.
fragment float4 flakeF(FlakeOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    if (in.behind > 0.5 && u.clear.z > 0) {                  // hidden by the active window (rounded rectangle)
        float2 q = abs(in.world - u.clear.xy - u.clear.zw / 2) - u.clear.zw / 2 + 16;
        if (length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) < 16) discard_fragment();
    }
    float d = length(in.uv);
    float core = 1 - smoothstep(in.r * (1 - in.soft) - 0.4, in.r + 0.4, d);
    float rim = (1 - smoothstep(in.r - 0.3, in.r + 1.9, d)) * 0.10;
    float a = core * in.alpha, s = rim * in.alpha * (1 - a);
    return float4(float3(0.86, 0.905, 0.97) * a + float3(0.36, 0.45, 0.60) * s, a + s);
}

struct DriftIn { float2 pos; float d; float h; float slope; float u; float drape; float firm; };
struct DriftOut { float4 pos [[position]]; float d; float h; float slope; float u; float drape; float firm; };

vertex DriftOut driftV(uint v [[vertex_id]], const device DriftIn* p [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    DriftOut o;
    o.pos = toClip(p[v].pos, u);
    o.d = p[v].d; o.h = p[v].h; o.slope = p[v].slope; o.u = p[v].u; o.drape = p[v].drape; o.firm = p[v].firm;
    return o;
}

static float hash(float2 p) { return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1,0)), f.x), mix(hash(i + float2(0,1)), hash(i + float2(1,1)), f.x), f.y);
}

// Low sun from the upper left, blue light from the sky everywhere else.
static float3 lightSnow(float3 n, float sky) {
    float sun = max(dot(n, normalize(float3(-0.42, 0.74, 0.52))), 0.0);
    float lit = clamp(0.16 + 0.80 * sun + 0.10 * n.y, 0.0, 1.0) * mix(0.78, 1.0, sky);
    return mix(float3(0.60, 0.69, 0.85), float3(1.0, 0.998, 0.99), smoothstep(0.08, 1.02, lit));
}

// The drift is shaded as a thick rounded body: a lit upper surface rolling over into a soft, sky-lit face.
fragment float4 driftF(DriftOut in [[stage_in]]) {
    float present = smoothstep(0.2, 1.6, in.h), up = in.h - in.d;
    float2 q = float2(in.u, up);

    if (in.drape > 0.5) {                                    // a hanging lip: bright on top, shadowed underneath
        float d = in.d / sqrt(1 + in.slope * in.slope);
        float a = smoothstep(-0.45, 0.45, d) * present;
        float halo = d < 0.45 ? 0.32 * exp(min(d, 0.0) / 1.6) * present * (1 - a) : 0;
        float k = smoothstep(0.0, 5.0, d + noise(q * 0.4) * 1.5);
        float3 c = lightSnow(normalize(float3(-in.slope * 0.4, mix(-0.15, 0.8, k), 0.6)), 1.0);
        return float4(c * a + float3(0.30, 0.38, 0.54) * halo, a + halo);
    }

    float fringe = noise(float2(in.u * 0.16, 3.7)) * 2.2 * smoothstep(3.0, 9.0, in.h);   // spills slightly over the edge
    float body = smoothstep(-0.5, 0.5, up + fringe);
    // Soft shadow cast on whatever is underneath.
    float cast = 0.20 * exp(min(up + fringe, 0.0) / 1.9) * smoothstep(0.5, 6.0, in.h) * (1 - body);
    float4 under = float4(float3(0.16, 0.22, 0.36) * cast, cast);
    if (body <= 0) return under;
    float d = in.d / sqrt(1 + in.slope * in.slope);
    float a = smoothstep(-0.5, 0.5, d) * present;
    float halo = d < 0.5 ? 0.16 * exp(min(d, 0.0) / 1.3) * present * (1 - a) : 0;

    float roll = clamp(d / min(max(in.h * 1.05, 4.0), 24.0), 0.0, 1.0);          // 0 at the crest, 1 on the face
    float tilt = 0.15 + roll * 1.25;
    float3 n = float3(-in.slope * (1 - 0.65 * roll), cos(tilt), sin(tilt));
    // Soft lumps, finer and looser when fresh, broader once packed.
    float f = mix(0.30, 0.17, in.firm), e = 0.6;
    float2 p = q * f, p2 = q * f * 2.7 + 11;
    float n0 = noise(p), m0 = noise(p2);
    float2 bump = float2(noise(p + float2(e, 0)) - n0, noise(p + float2(0, e)) - n0)
                + 0.45 * float2(noise(p2 + float2(e, 0)) - m0, noise(p2 + float2(0, e)) - m0);
    n.xy -= bump * mix(0.26, 0.36, in.firm);
    float sky = smoothstep(-3.0, 13.0, up) * (0.92 + 0.08 * n0);                  // darker where it meets the edge
    float3 c = lightSnow(normalize(n), sky);
    c = mix(c, c * float3(0.955, 0.972, 0.995), in.firm * 0.8);                  // packed snow is a touch bluer
    float g = hash(floor(q * 2.0));
    c += (g - 0.5) * mix(0.035, 0.018, in.firm);
    if (g > 0.9955 && d > 1) c = mix(c, float3(1), mix(0.9, 0.4, in.firm));      // crystals glint in fresh snow
    return float4(c * a + float3(0.36, 0.45, 0.60) * halo, a + halo) * body + under;
}

struct PieceIn { float2 pos; float2 half_; float angle; float alpha; float seed; float pad; };
struct PieceOut { float4 pos [[position]]; float2 uv; float2 half_; float angle; float alpha; float seed; };

vertex PieceOut pieceV(uint v [[vertex_id]], uint i [[instance_id]],
                       const device PieceIn* s [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    float2 l = (float2(v & 1, v >> 1) * 2 - 1) * (s[i].half_ + 2);
    float c = cos(s[i].angle), n = sin(s[i].angle);
    PieceOut o;
    o.pos = toClip(s[i].pos + float2(l.x * c - l.y * n, l.x * n + l.y * c), u);
    o.uv = l; o.half_ = s[i].half_; o.angle = s[i].angle; o.alpha = s[i].alpha; o.seed = s[i].seed;
    return o;
}

// A chunk of packed snow: a rough-edged block, lit as it turns.
fragment float4 slabF(PieceOut in [[stage_in]]) {
    float small = min(in.half_.x, in.half_.y), round_ = small * 0.7;
    float rough = (noise(in.uv * 0.20 + in.seed) - 0.5) * min(small * 0.55, 3.0) + (noise(in.uv * 0.8 + in.seed * 2) - 0.5) * 0.4;
    float2 q = abs(in.uv) - in.half_ + round_;
    float d = round_ - (length(max(q, 0.0)) + min(max(q.x, q.y), 0.0)) + rough - 0.4;   // distance inside
    float a = smoothstep(-0.45, 0.45, d);
    float halo = d < 0.45 ? 0.18 * exp(min(d, 0.0) / 1.2) * (1 - a) : 0;
    float c = cos(in.angle), s = sin(in.angle);
    float2 out_ = in.uv / in.half_; 
    float2 w = float2(out_.x * c - out_.y * s, out_.x * s + out_.y * c);
    float3 n = normalize(float3(w.x, -w.y + (noise(in.uv * 0.35 + in.seed) - 0.5) * 0.35, 0.65));
    float3 col = lightSnow(n, 1.0) + (hash(floor(in.uv * 2) + in.seed) - 0.5) * 0.025;
    return float4(col * a + float3(0.36, 0.45, 0.60) * halo, a + halo) * in.alpha;
}

// Airborne powder: a soft puff that thins into wisps.
fragment float4 mistF(PieceOut in [[stage_in]]) {
    float r = length(in.uv) / in.half_.x;
    if (r > 1) discard_fragment();
    float wisps = noise(in.uv * 0.07 + in.seed) * 0.75 + noise(in.uv * 0.17 + in.seed * 3) * 0.25;
    float a = pow(1 - r * r, 2.2) * mix(0.45, 1.0, smoothstep(0.1, 0.9, wisps)) * in.alpha;
    return float4(float3(0.88, 0.92, 0.98) * a, a);
}
"""

struct Uniforms { var origin: SIMD2<Float>; var size: SIMD2<Float>; var scale: Float; var pad: Float = 0; var clear = SIMD4<Float>() }
struct FlakeVertex { var pos: SIMD2<Float>; var r, alpha, soft: Float; var behind: Float = 0 }
struct DriftVertex { var pos: SIMD2<Float>; var d, h, slope, u: Float; var drape: Float = 0; var firm: Float = 0 }
struct PieceVertex { var pos, half: SIMD2<Float>; var angle, alpha, seed: Float; var pad: Float = 0 }

final class Renderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let flakePipe, driftPipe, slabPipe, mistPipe: MTLRenderPipelineState
    private let inFlight = DispatchSemaphore(value: 3)
    private var buffers: [[MTLBuffer?]] = Array(repeating: [nil, nil, nil, nil], count: 3)
    private var slot = 0
    private var flakeVerts: [FlakeVertex] = [], driftVerts: [DriftVertex] = []
    private var slabVerts: [PieceVertex] = [], mistVerts: [PieceVertex] = []

    init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else {
            throw NSError(domain: "Snowfall", code: 1, userInfo: [NSLocalizedDescriptionKey: "Metal is not available"])
        }
        device = d; queue = q
        let lib = try d.makeLibrary(source: shaderSource, options: nil)
        func pipe(_ v: String, _ f: String) throws -> MTLRenderPipelineState {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: v); p.fragmentFunction = lib.makeFunction(name: f)
            let c = p.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm; c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try d.makeRenderPipelineState(descriptor: p)
        }
        flakePipe = try pipe("flakeV", "flakeF"); driftPipe = try pipe("driftV", "driftF")
        slabPipe = try pipe("pieceV", "slabF"); mistPipe = try pipe("pieceV", "mistF")
    }

    private func build(_ sim: Sim) {
        flakeVerts.removeAll(keepingCapacity: true); driftVerts.removeAll(keepingCapacity: true)
        slabVerts.removeAll(keepingCapacity: true); mistVerts.removeAll(keepingCapacity: true)
        for s in sim.surfaces where s.n > 4 {
            @inline(__always) func height(_ i: Int) -> Float {
                let a = max(0, i - 1), b = min(s.n - 1, i + 1)
                return (s.h[a] + 2 * s.h[i] + s.h[b]) / 4
            }
            let pad: Float = 4
            var prev: (DriftVertex, DriftVertex)? = nil
            for i in 0..<s.n {
                let h = height(i)
                guard s.visible[i], h > 0.15 else { prev = nil; continue }
                let l = max(0, i - 5), m = min(s.n - 1, i + 5), slope = (height(l) - height(m)) / (Float(max(1, m - l)) * DX)
                let x = i == 0 ? s.x : i == s.n - 1 ? s.x + s.width : s.x + (Float(i) + 0.5) * DX, base = s.top + s.corner(i) + 1, u = (Float(i) + 0.5) * DX
                let up: Float = s.draped ? -1 : 1, flag: Float = s.draped ? 1 : 0, rest = s.draped ? base - 1 : base
                let under: Float = s.draped ? 0 : 7   // room below the edge for the fringe and shadow
                let t = DriftVertex(pos: [x, rest - up * (h + pad)], d: -pad, h: h, slope: -slope, u: u, drape: flag, firm: s.firm[i])
                let b = DriftVertex(pos: [x, rest + under], d: h + under, h: h, slope: -slope, u: u, drape: flag, firm: s.firm[i])
                if let (pt, pb) = prev { driftVerts.append(contentsOf: [pt, pb, t, t, pb, b]) }
                prev = (t, b)
            }
        }
        for p in sim.powder {
            let fade = clampf((14 - p.age) / 2, 0, 1)
            // Most fine grains are a faint speckle inside the haze; a few catch the light.
            flakeVerts.append(p.bright ? FlakeVertex(pos: [p.x, p.y], r: p.r, alpha: 0.93 * fade, soft: 0.45)
                                       : FlakeVertex(pos: [p.x, p.y], r: p.r * 1.5, alpha: 0.26 * fade, soft: 1))
        }
        for b in sim.slabs { slabVerts.append(PieceVertex(pos: [b.x, b.y], half: [b.w / 2 + 0.6, b.h / 2 + 0.6], angle: b.angle, alpha: 1, seed: b.seed)) }
        for m in sim.mist {
            let fade = smooth(0, 0.12, m.age) * (1 - smooth(m.life * 0.35, m.life, m.age))
            mistVerts.append(PieceVertex(pos: [m.x, m.y], half: [m.r, m.r], angle: m.seed, alpha: m.alpha * fade * 1.5, seed: m.seed))
        }
        for f in sim.flakes where f.y > sim.screen.y - 12 {
            let near = f.z > 0.8
            flakeVerts.append(FlakeVertex(pos: [f.x, f.y], r: f.r, alpha: near ? 0.34 : 0.62 + f.z * 0.45, soft: near ? 0.95 : 0.6, behind: 1))
        }
    }

    private func upload<T>(_ a: [T], _ which: Int) -> MTLBuffer? {
        let bytes = a.count * MemoryLayout<T>.stride
        guard bytes > 0 else { return nil }
        if (buffers[slot][which]?.length ?? 0) < bytes {
            buffers[slot][which] = device.makeBuffer(length: bytes * 3 / 2, options: .storageModeShared)
        }
        let b = buffers[slot][which]
        a.withUnsafeBytes { b?.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        return b
    }

    /// Draws one frame. Pass a drawable to show it, or wait for the result when drawing to a texture.
    func draw(_ sim: Sim, to texture: MTLTexture, scale: Float, drawable: CAMetalDrawable?, clear: MTLClearColor = MTLClearColor()) {
        inFlight.wait()
        guard let cb = queue.makeCommandBuffer() else { inFlight.signal(); return }
        slot = (slot + 1) % 3
        build(sim)
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = texture
        rp.colorAttachments[0].loadAction = .clear; rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = clear
        var u = Uniforms(origin: [sim.screen.x, sim.screen.y], size: [sim.screen.w, sim.screen.h], scale: scale)
        if sim.keepActiveClear, let a = sim.active { u.clear = [a.x, a.y, a.w, a.h] }
        if let e = cb.makeRenderCommandEncoder(descriptor: rp) {
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            if let b = upload(driftVerts, 0) {
                e.setRenderPipelineState(driftPipe); e.setVertexBuffer(b, offset: 0, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: driftVerts.count)
            }
            if let b = upload(slabVerts, 2) {
                e.setRenderPipelineState(slabPipe); e.setVertexBuffer(b, offset: 0, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: slabVerts.count)
            }
            if let b = upload(flakeVerts, 1) {
                e.setRenderPipelineState(flakePipe); e.setVertexBuffer(b, offset: 0, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: flakeVerts.count)
            }
            if let b = upload(mistVerts, 3) {
                e.setRenderPipelineState(mistPipe); e.setVertexBuffer(b, offset: 0, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: mistVerts.count)
            }
            e.endEncoding()
        }
        let sem = inFlight
        cb.addCompletedHandler { _ in sem.signal() }
        if let drawable { cb.present(drawable) }
        cb.commit()
        if drawable == nil { cb.waitUntilCompleted() }
    }

    func image(_ sim: Sim, scale: Float = 2) -> CGImage? {
        let w = Int(sim.screen.w * scale), h = Int(sim.screen.h * scale)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]; td.storageMode = .shared
        guard let t = device.makeTexture(descriptor: td) else { return nil }
        draw(sim, to: t, scale: scale, drawable: nil)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        t.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
    }
}
