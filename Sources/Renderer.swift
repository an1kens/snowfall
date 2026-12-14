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

struct DriftIn { float2 pos; float d; float h; float slope; float u; float drape; };
struct DriftOut { float4 pos [[position]]; float d; float h; float slope; float u; float drape; };

vertex DriftOut driftV(uint v [[vertex_id]], const device DriftIn* p [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    DriftOut o;
    o.pos = toClip(p[v].pos, u);
    o.d = p[v].d; o.h = p[v].h; o.slope = p[v].slope; o.u = p[v].u; o.drape = p[v].drape;
    return o;
}

static float hash(float2 p) { return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1,0)), f.x), mix(hash(i + float2(0,1)), hash(i + float2(1,1)), f.x), f.y);
}

fragment float4 driftF(DriftOut in [[stage_in]]) {
    float d = in.d / sqrt(1 + in.slope * in.slope);          // distance from the snow line
    float up = in.h - in.d;                                  // height above the resting edge
    float present = smoothstep(0.2, 1.6, in.h);
    float a = smoothstep(-0.45, 0.45, d) * present;
    float halo = d < 0.45 ? 0.20 * exp(min(d, 0.0) / 1.3) * present * (1 - a) : 0;
    float2 q = float2(in.u, up);
    float lump = noise(q * 0.16) * 0.6 + noise(q * 0.42) * 0.4;
    float shade = smoothstep(1.0, 24.0, d + lump * 7) * 0.75;
    shade += (1 - smoothstep(0.0, 3.5, up)) * 0.28;          // contact shadow where snow meets the edge
    shade += clamp(in.slope * 0.22, -0.10, 0.30) * exp(-max(d, 0.0) / 9); // low light from the left
    if (in.drape > 0.5) {                                    // a hanging lip: bright on top, shadowed along its underside
        halo *= 1.7;
        shade = (1 - smoothstep(0.0, 4.5, d + lump * 1.5)) * 0.55;
    }
    float3 c = mix(float3(0.995, 0.998, 1.0), float3(0.63, 0.72, 0.86), clamp(shade, 0.0, 1.0));
    float g = hash(floor(q * 1.4));
    c += (g - 0.5) * 0.022;
    if (g > 0.992 && d > 1) c = mix(c, float3(1), 0.8);      // a few bright crystals
    return float4(c * a + float3(0.36, 0.45, 0.60) * halo, a + halo);
}
"""

struct Uniforms { var origin: SIMD2<Float>; var size: SIMD2<Float>; var scale: Float; var pad: Float = 0; var clear = SIMD4<Float>() }
struct FlakeVertex { var pos: SIMD2<Float>; var r, alpha, soft: Float; var behind: Float = 0 }
struct DriftVertex { var pos: SIMD2<Float>; var d, h, slope, u: Float; var drape: Float = 0 }

final class Renderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let flakePipe: MTLRenderPipelineState, driftPipe: MTLRenderPipelineState
    private let inFlight = DispatchSemaphore(value: 3)
    private var buffers: [[MTLBuffer?]] = Array(repeating: [nil, nil], count: 3)
    private var slot = 0
    private var flakeVerts: [FlakeVertex] = [], driftVerts: [DriftVertex] = []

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
    }

    private func build(_ sim: Sim) {
        flakeVerts.removeAll(keepingCapacity: true); driftVerts.removeAll(keepingCapacity: true)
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
                let slope = (height(max(0, i - 1)) - height(min(s.n - 1, i + 1))) / (2 * DX)
                let x = i == 0 ? s.x : i == s.n - 1 ? s.x + s.width : s.x + (Float(i) + 0.5) * DX, base = s.top + s.corner(i) + 1, u = (Float(i) + 0.5) * DX
                let up: Float = s.draped ? -1 : 1, flag: Float = s.draped ? 1 : 0, rest = s.draped ? base - 1 : base
                let t = DriftVertex(pos: [x, rest - up * (h + pad)], d: -pad, h: h, slope: -slope, u: u, drape: flag)
                let b = DriftVertex(pos: [x, rest], d: h, h: h, slope: -slope, u: u, drape: flag)
                if let (pt, pb) = prev { driftVerts.append(contentsOf: [pt, pb, t, t, pb, b]) }
                prev = (t, b)
            }
        }
        for p in sim.powder {
            let fade = clampf((14 - p.age) / 2, 0, 1)
            flakeVerts.append(FlakeVertex(pos: [p.x, p.y], r: p.r, alpha: 0.93 * fade, soft: 0.45))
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
            if let b = upload(flakeVerts, 1) {
                e.setRenderPipelineState(flakePipe); e.setVertexBuffer(b, offset: 0, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: flakeVerts.count)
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
