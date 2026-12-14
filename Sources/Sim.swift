import Foundation

let DX: Float = 2   // width of one snow column, in points

struct Rect { var x: Float, y: Float, w: Float, h: Float
    var maxX: Float { x + w }; var maxY: Float { y + h } }

struct Flake { var x, y, vx, vy, r, z, phase, sway: Float }          // z: 0 far … 1 near the viewer
struct Powder { var x, y, vx, vy, vol, r, age: Float; var ignore: UInt32 }

@inline(__always) func rnd(_ a: Float, _ b: Float) -> Float { Float.random(in: a...b) }
@inline(__always) func clampf(_ v: Float, _ a: Float, _ b: Float) -> Float { min(max(v, a), b) }
@inline(__always) func smooth(_ a: Float, _ b: Float, _ v: Float) -> Float {
    let t = clampf((v - a) / (b - a), 0, 1); return t * t * (3 - 2 * t)
}

/// Something snow can rest on: a window's top edge, the Dock, or the bottom of the screen.
final class Surface {
    enum Kind { case window, dock, floor }
    let id: UInt32, kind: Kind
    var x: Float, top: Float
    var h: [Float]
    var visible: [Bool]
    var loose: [Float]   // 1 just disturbed … 0 settled and bonded; loose snow slumps to a gentler slope
    var cap: [Float] = []
    var headroom: Float = 1000
    /// No room above (the window touches the menu bar): snow hangs over the top edge as a thin lip instead.
    var draped: Bool { kind == .window && headroom < 10 }
    // Motion, for shedding and shake detection
    var vx: Float = 0, vy: Float = 0, lastTime = 0.0
    var sign = (x: 0, y: 0), reversals: [Double] = []
    var avalanche: (left: Float, right: Float)? = nil
    var lastAvalanche = -10.0
    var missingSince: Double? = nil

    init(id: UInt32, kind: Kind, x: Float, top: Float, width: Float) {
        self.id = id; self.kind = kind; self.x = x; self.top = top
        let n = max(1, Int(width / DX))
        h = Array(repeating: 0, count: n); visible = Array(repeating: true, count: n)
        loose = Array(repeating: 0, count: n)
    }
    var n: Int { h.count }
    var width: Float { Float(h.count) * DX }
    var cornerRadius: Float { switch kind { case .window: 16; case .dock: 22; case .floor: 0 } }
    var volume: Float { h.reduce(0, +) * DX }

    /// How far the edge has curved down at column i, for rounded corners.
    @inline(__always) func corner(_ i: Int) -> Float {
        let r = cornerRadius; if r == 0 { return 0 }
        let d = min(Float(i) + 0.5, Float(n - i) - 0.5) * DX
        if d >= r { return 0 }
        return r - (r * r - (r - d) * (r - d)).squareRoot()
    }

    /// Uneven limit on depth: this is what turns a flat layer into drifts.
    func rebuildCaps(depth: Float) {
        let base: Float = draped ? 8.5 * min(depth, 1.3) : min((kind == .floor ? 34 : kind == .dock ? 15 : 23) * depth, headroom)
        let s = Float(id % 997)
        cap = (0..<n).map { i in
            let u = Float(i) * DX
            let noise = 0.5 + 0.25 * sin(u / 71 + s) + 0.15 * sin(u / 29 + s * 2.3) + 0.10 * sin(u / 13 + s * 0.7)
            var c = base * (0.5 + 0.5 * noise)
            if kind != .floor {
                let d = min(Float(i), Float(n - 1 - i)) * DX
                c *= smooth(cornerRadius * 0.2, cornerRadius * 1.8, d)
            }
            return c
        }
    }
}

final class Sim {
    let screen: Rect
    let menuBar: Float
    var flakes: [Flake] = []
    var powder: [Powder] = []
    var surfaces: [Surface] = []
    private var stash: [UInt32: [Float]] = [:]

    // Settings
    var density: Float = 260 { didSet { if oldValue != density { matchFlakeCount() } } }  // flakes per million sq pt
    var windBase: Float = 18
    var depth: Float = 1 { didSet { surfaces.forEach { $0.rebuildCaps(depth: depth) } } }
    var melting: Float = 0
    var keepActiveClear = true
    /// Off: no new flakes. Those in the air finish falling, and settled snow stays and can still be played with.
    var snowing = true {
        didSet {
            guard oldValue != snowing else { return }
            if snowing { matchFlakeCount() } else { flakes.removeAll { $0.y < screen.y } }
        }
    }
    private(set) var active: Rect? = nil   // the frontmost window; flakes fall behind it

    private(set) var time = 0.0
    private(set) var wind: Float = 0
    private var frame = 0
    private var cursor: (x: Float, y: Float)? = nil
    private var cursorV: (x: Float, y: Float) = (0, 0)
    var lastSpaceChange = -10.0
    private let powderLimit = 3500

    init(screen: Rect, menuBar: Float) {
        self.screen = screen; self.menuBar = menuBar
        let f = Surface(id: 1, kind: .floor, x: screen.x, top: screen.maxY, width: screen.w)
        f.rebuildCaps(depth: 1)
        surfaces = [f]
        matchFlakeCount()
    }

    // MARK: Falling snow

    private func matchFlakeCount() {
        guard snowing else { return }
        let want = Int(density * screen.w * screen.h / 1_000_000)
        while flakes.count < want { flakes.append(newFlake(y: screen.y - rnd(0, screen.h))) }
        if flakes.count > want { flakes.removeLast(flakes.count - want) }
    }

    private func newFlake(y: Float) -> Flake {
        let roll = Float.random(in: 0...1)
        let z: Float = roll < 0.10 ? rnd(0.82, 1) : roll < 0.62 ? rnd(0.35, 0.7) : rnd(0, 0.3)
        let r: Float = z > 0.8 ? rnd(4.5, 8) : 0.8 + z * 2.6
        let fall = 34 + z * 62 + rnd(-6, 6)
        return Flake(x: rnd(screen.x - 120, screen.maxX + 120), y: y, vx: 0, vy: fall, r: r, z: z,
                     phase: rnd(0, 6.28), sway: rnd(0.5, 1.5))
    }

    // MARK: Windows

    func sync(_ snap: DesktopSnapshot) {
        let t = snap.time
        active = snap.windows.first(where: { $0.collects }).map {
            Rect(x: Float($0.rect.minX), y: Float($0.rect.minY), w: Float($0.rect.width), h: Float($0.rect.height))
        }
        var seen = Set<UInt32>()
        for w in snap.windows where w.collects {
            let x = Float(w.rect.minX), y = Float(w.rect.minY), width = Float(w.rect.width)
            seen.insert(w.id)
            if let s = surfaces.first(where: { $0.id == w.id && $0.kind == .window }) {
                s.missingSince = nil
                track(s, x: x, top: y, width: width, t: t)
            } else {
                let s = Surface(id: w.id, kind: .window, x: x, top: y, width: width)
                s.lastTime = t
                if let old = stash.removeValue(forKey: w.id), old.count == s.n { s.h = old }
                setHeadroom(s); s.rebuildCaps(depth: depth)
                surfaces.append(s)
            }
        }
        if let d = snap.dock, Float(d.midX) > screen.x, Float(d.midX) < screen.maxX,
           Float(d.midY) > screen.y, Float(d.midY) < screen.maxY {
            if let s = surfaces.first(where: { $0.kind == .dock }) {
                if abs(s.x - Float(d.minX)) > 0.5 || abs(s.width - Float(d.width)) > DX || s.top != Float(d.minY) {
                    resize(s, x: Float(d.minX), width: Float(d.width)); s.top = Float(d.minY)
                }
            } else {
                let s = Surface(id: 2, kind: .dock, x: Float(d.minX), top: Float(d.minY), width: Float(d.width))
                s.rebuildCaps(depth: depth); surfaces.append(s)
            }
        } else if let i = surfaces.firstIndex(where: { $0.kind == .dock }) {
            releaseAll(surfaces[i]); surfaces.remove(at: i)
        }

        // A window that disappears drops its snow, unless it only went to another Space.
        surfaces.removeAll { s in
            guard s.kind == .window, !seen.contains(s.id) else { return false }
            guard let since = s.missingSince else { s.missingSince = t; return false }
            if t - since < 0.2 { return false }
            if abs(t - lastSpaceChange) < 1.2 {
                if stash.count > 80 { stash.removeAll() }
                stash[s.id] = s.h
            } else { releaseAll(s) }
            return true
        }
        updateVisibility(snap)
    }

    private func setHeadroom(_ s: Surface) {
        // Drifts stop at the menu bar, so a window right below it gathers nothing.
        let room = max(0, s.top - screen.y - menuBar)
        guard room != s.headroom else { return }
        let was = s.draped
        s.headroom = room; s.rebuildCaps(depth: depth)
        if s.draped, !was, s.volume > 0 {   // pushed up against the menu bar: only a lip's worth fits
            for i in 0..<s.n where s.h[i] > s.cap[i] {
                if i < s.visible.count, s.visible[i] {
                    emit((s.h[i] - s.cap[i]) * DX, x: s.x + Float(i) * DX, y: s.top + 2, vx: 0, vy: 10, spread: 25, grain: 10, ignore: s.id)
                }
                s.h[i] = s.cap[i]
            }
        }
    }

    private func track(_ s: Surface, x: Float, top: Float, width: Float, t: Double) {
        let dt = Float(t - s.lastTime)
        guard dt > 0.004 else { return }
        s.lastTime = t
        if max(1, Int(width / DX)) != s.n {
            resize(s, x: x, width: width)
            s.top = top; s.vx = 0; s.vy = 0
        } else {
            let step = max(dt, 1.0 / 75)
            let vx = clampf((x - s.x) / step, -4000, 4000), vy = clampf((top - s.top) / step, -4000, 4000)
            s.vx += (vx - s.vx) * 0.45; s.vy += (vy - s.vy) * 0.45
            s.x = x; s.top = top
            detectShake(s, t)
        }
        setHeadroom(s)
    }

    private func detectShake(_ s: Surface, _ t: Double) {
        let sx = s.vx > 220 ? 1 : s.vx < -220 ? -1 : 0, sy = s.vy > 220 ? 1 : s.vy < -220 ? -1 : 0
        if sx != 0 { if s.sign.x == -sx { s.reversals.append(t) }; s.sign.x = sx }
        if sy != 0 { if s.sign.y == -sy { s.reversals.append(t) }; s.sign.y = sy }
        s.reversals.removeAll { t - $0 > 0.9 }
        if s.reversals.isEmpty, sx == 0, sy == 0, abs(s.vx) + abs(s.vy) < 5 { s.sign = (0, 0) }
        if s.reversals.count >= 3, t - s.lastAvalanche > 1 {
            s.lastAvalanche = t; s.reversals = []
            let crack = rnd(0.2, 0.8) * s.width
            s.avalanche = (crack, crack)
        }
    }

    private func resize(_ s: Surface, x: Float, width: Float) {
        // Keep the snow still on screen while the edge grows or shrinks under it.
        let n = max(1, Int(width / DX)), shift = Int(((x - s.x) / DX).rounded())
        var nh = [Float](repeating: 0, count: n)
        for i in 0..<s.n where s.h[i] > 0 {
            let j = i - shift
            if j >= 0, j < n { nh[j] = s.h[i] }
            else if i < s.visible.count, s.visible[i] {
                emit(s.h[i] * DX, x: s.x + Float(i) * DX, y: s.top, vx: 0, vy: 0, spread: 25, grain: 10, ignore: s.id)
            }
        }
        s.h = nh; s.x = x
        s.loose = Array(repeating: 0, count: n)
        s.visible = Array(repeating: true, count: n)
        s.rebuildCaps(depth: depth)
    }

    private func updateVisibility(_ snap: DesktopSnapshot) {
        let order = Dictionary(snap.windows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for s in surfaces {
            let front: [WinInfo]
            switch s.kind {
            case .window: front = order[s.id].map { Array(snap.windows[..<$0]) } ?? []
            case .dock: front = []
            case .floor: front = []
            }
            let y = s.top - 1
            var v = [Bool](repeating: true, count: s.n)
            if s.kind != .floor, s.top < screen.y + menuBar - 1 || s.top >= screen.maxY { v = Array(repeating: false, count: s.n) }
            func hide(_ x0: Float, _ x1: Float) {
                let a = max(0, Int(((x0 - s.x) / DX).rounded(.down))), b = min(s.n - 1, Int(((x1 - s.x) / DX).rounded(.up)) - 1)
                if a <= b { for i in a...b { v[i] = false } }
            }
            let reach = s.draped ? s.top + 8 : y   // a lip hangs down, so a window just below its edge hides it too
            for f in front where Float(f.rect.minY) <= reach && Float(f.rect.maxY) > y {
                hide(Float(f.rect.minX), Float(f.rect.maxX))
            }
            if s.kind != .dock, let d = snap.dock, Float(d.minY) <= y, Float(d.maxY) + 12 > y {
                hide(Float(d.minX), Float(d.maxX))
            }
            s.visible = v
        }
    }

    // MARK: Cursor

    /// Sweeps the cursor, as a solid disc, from where it was to where it is now.
    func moveCursor(to p: (x: Float, y: Float), dt: Float) {
        defer { cursor = p }
        guard let c = cursor, dt > 0 else { return }
        let dx = p.x - c.x, dy = p.y - c.y, dist = (dx * dx + dy * dy).squareRoot()
        let v = (x: clampf(dx / dt, -5000, 5000), y: clampf(dy / dt, -5000, 5000))
        cursorV.x += (v.x - cursorV.x) * 0.5; cursorV.y += (v.y - cursorV.y) * 0.5
        if dist < 0.3 { return }
        let R: Float = 13, speed = min(dist / dt, 5000)
        let steps = min(80, Int(dist / 6) + 1)
        for s in surfaces {
            let deepest = (s.h.max() ?? 0)
            if deepest < 0.3 { continue }
            let low = s.draped ? s.top + deepest : s.top, high = s.draped ? s.top : s.top - deepest
            if min(c.y, p.y) - R > low || max(c.y, p.y) + R < high { continue }
            if max(c.x, p.x) + R < s.x || min(c.x, p.x) - R > s.x + s.width { continue }
            for k in 1...steps {
                let f = Float(k) / Float(steps)
                plough(s, cx: c.x + dx * f, cy: c.y + dy * f, R: R, vx: v.x, vy: v.y, speed: speed)
            }
        }
    }

    private func plough(_ s: Surface, cx: Float, cy: Float, R: Float, vx: Float, vy: Float, speed: Float) {
        if !s.draped, cy - R > s.top { return }
        let a = max(0, Int((cx - R - s.x) / DX)), b = min(s.n - 1, Int((cx + R - s.x) / DX))
        if a > b { return }
        var removed: Float = 0
        for i in a...b where s.visible[i] && s.h[i] > 0 {
            let ox = s.x + (Float(i) + 0.5) * DX - cx, q = R * R - ox * ox
            if q <= 0 { continue }
            let chord = q.squareRoot()
            if s.draped {
                if cy + chord <= s.top || cy - chord >= s.top + s.h[i] { continue }
                let left = clampf(cy - chord - s.top, 0, s.h[i])
                removed += s.h[i] - left; s.h[i] = left
                continue
            }
            if cy + chord <= s.top - s.h[i] || cy - chord >= s.top { continue }
            let left = clampf(s.top - (cy + chord), 0, s.h[i])
            removed += s.h[i] - left; s.h[i] = left
        }
        guard removed > 0 else { return }
        let vol = removed * DX
        if s.draped {   // nothing holds a lip up from below: most of it crumbles off, a little smears along
            let dir: Float = vx >= 0 ? 1 : -1
            for i in max(0, a - 8)...min(s.n - 1, b + 8) { s.loose[i] = 1 }
            mound(s, vol * 0.3, center: cx + dir * (R + 12), reach: 22, side: dir)
            emit(vol * 0.7, x: cx, y: s.top + 4, vx: vx * 0.25, vy: 10 + max(0, vy * 0.2), spread: 25 + speed * 0.04, grain: 6, ignore: s.id)
            return
        }
        let flick = clampf((speed - 250) / 1300, 0.04, 0.9)   // slow pushes pile up; quick flicks throw powder
        emit(vol * flick, x: cx, y: min(cy, s.top - 2), vx: vx * 0.38, vy: min(0, vy * 0.38) - 25 - speed * 0.07,
             spread: 30 + speed * 0.09, grain: 4, ignore: 0)
        // The rest is pushed into a broad mound ahead of the cursor, or to both sides when pressing down.
        // As the mound grows, more of it slips around the cursor or over the front of the edge.
        let rest = vol * (1 - flick), sideways = abs(vx) > abs(vy) * 0.4
        for i in max(0, a - 12)...min(s.n - 1, b + 12) { s.loose[i] = 1 }
        let sides: [Float] = sideways ? [vx > 0 ? 1 : -1] : [-1, 1]
        for side in sides {
            let share = rest / Float(sides.count)
            let front = cx + side * (R + 12)
            let height = s.h[min(max(0, Int((front - s.x) / DX)), s.n - 1)]
            let full = smooth(14, 30, height)
            mound(s, share * (1 - 0.85 * full), center: cx + side * (R + 16), reach: 26, side: side)
            mound(s, share * 0.25 * full, center: cx - side * (R + 10), reach: 24, side: -side)
            emit(share * 0.60 * full, x: front + rnd(-12, 12), y: s.top - height * rnd(0.4, 0.9), vx: side * min(speed, 300) * 0.3, vy: 5,
                 spread: 22, grain: 9, ignore: s.kind == .floor ? 0 : s.id)
        }
    }

    /// Lays snow down as a smooth, rounded hump. What falls past the end of the edge drops off it.
    private func mound(_ s: Surface, _ volume: Float, center: Float, reach: Float, side: Float) {
        guard volume > 0 else { return }
        let k = Int(reach / DX), mid = Int(((center - s.x) / DX).rounded(.down))
        var total: Float = 0
        for j in -k...k { total += 1 + cos(Float(j) / Float(k + 1) * .pi) }
        var lost: Float = 0
        for j in -k...k {
            let v = volume * (1 + cos(Float(j) / Float(k + 1) * .pi)) / total, i = mid + j
            if i >= 0, i < s.n { s.h[i] += v / DX; s.loose[i] = 1 } else { lost += v }
        }
        if s.kind != .floor {
            emit(lost, x: side > 0 ? s.x + s.width + 2 : s.x - 2, y: s.top - 2, vx: side * 45, vy: -8, spread: 18, grain: 6, ignore: s.id)
        }
    }

    // MARK: Loose snow

    /// Turns a volume of resting snow into flying grains. Small amounts are emitted by chance, so totals balance.
    func emit(_ volume: Float, x: Float, y: Float, vx: Float, vy: Float, spread: Float, grain: Float, ignore: UInt32) {
        guard volume > 0, powder.count < powderLimit else { return }
        let want = volume / grain
        var count = Int(want); if rnd(0, 1) < want - Float(count) { count += 1 }
        let n = min(count, 60)
        guard n > 0 else { return }
        let vol = grain * Float(count) / Float(n)
        for _ in 0..<n {
            let k = rnd(0.35, 1.1)
            let v = vol * rnd(0.6, 1.4)
            powder.append(Powder(x: x + rnd(-3, 3), y: y + rnd(-3, 1), vx: vx * k + rnd(-spread, spread),
                                 vy: vy * k + rnd(-spread, spread * 0.4), vol: v,
                                 r: clampf((v / .pi).squareRoot() * rnd(0.8, 1.15), 0.7, 5), age: 0, ignore: ignore))
        }
    }

    private func shed(_ s: Surface, _ a: Int, _ b: Int, fraction: Float) {
        var i = max(0, a)
        let end = min(b, s.n - 1)
        while i <= end {
            let e = min(i + 3, end)
            var vol: Float = 0, tall: Float = 0
            for j in i...e { vol += s.h[j] * fraction * DX; tall = max(tall, s.h[j]); s.h[j] *= 1 - fraction }
            if s.visible[i], vol > 0 {
                let x = s.x + (Float(i + e) / 2 + 0.5) * DX
                let up: Float = s.draped ? -1 : 1
                emit(vol * 0.85, x: x, y: s.top - up * tall * rnd(0.1, 0.9), vx: s.vx * 0.3, vy: s.vy * 0.2 + 15, spread: 35, grain: 14, ignore: s.id)
                emit(vol * 0.15, x: x, y: s.top - up * tall, vx: s.vx * 0.15, vy: -35 * up, spread: 55, grain: 2.5, ignore: s.id)
            }
            i = e + 1
        }
    }

    private func releaseAll(_ s: Surface) { shed(s, 0, s.n - 1, fraction: 1) }

    // MARK: Resting snow

    private func deposit(_ s: Surface, at i: Int, volume: Float, spread: Int, force: Bool) {
        let cap = max(s.cap[i], 0.01), fill = s.h[i] / (force ? cap * 1.5 + 3 : cap)
        let v = volume * max(0, 1 - fill)
        if v <= 0 { return }
        var total: Float = 0
        for k in -spread...spread { total += 1 - abs(Float(k)) / Float(spread + 1) }
        for k in -spread...spread {
            let j = i + k
            if j >= 0, j < s.n { s.h[j] += v * (1 - abs(Float(k)) / Float(spread + 1)) / total / DX }
        }
    }

    private func settle(_ s: Surface, dt: Float) {
        let n = s.n
        guard n > 2 else { return }
        // Bonded snow holds about 42 degrees; freshly disturbed snow flows until it's nearer 27.
        for pass in 0..<10 {
            let forward = (frame + pass) % 2 == 0
            for q in 0..<(n - 1) {
                let i = forward ? q : n - 2 - q
                let d = s.h[i + 1] - s.h[i]
                let steep = (0.9 - 0.4 * max(s.loose[i], s.loose[i + 1])) * DX
                if d > steep { let m = (d - steep) * 0.4; s.h[i + 1] -= m; s.h[i] += m }
                else if d < -steep { let m = (-d - steep) * 0.4; s.h[i] -= m; s.h[i + 1] += m }
            }
        }
        let calm = exp(-dt * 0.9)
        for i in 0..<n { s.loose[i] = s.loose[i] < 0.02 ? 0 : s.loose[i] * calm }
        for i in 1..<(n - 1) {   // round off lone spikes, and the crests of loose snow
            let l = s.h[i - 1] + s.h[i + 1] - 2 * s.h[i]
            if abs(l) > 0.7 - 0.6 * s.loose[i] { s.h[i] += l * 0.12; s.h[i - 1] -= l * 0.06; s.h[i + 1] -= l * 0.06 }
        }
        for i in 0..<n where s.h[i] < 0 { s.h[i] = 0 }
        if s.kind != .floor {   // too deep at an edge: it slides off
            for (i, side) in [(0, Float(-1)), (n - 1, Float(1))] where s.h[i] > 3 {
                let m = (s.h[i] - 3) * min(1, dt * 10); s.h[i] -= m
                if s.visible[i] { emit(m * DX, x: s.x + (side < 0 ? -2 : s.width + 2), y: s.top, vx: side * 25, vy: 0, spread: 12, grain: 5, ignore: s.id) }
            }
        }
        if s.draped { for i in 0..<n where s.h[i] > s.cap[i] + 2 { s.h[i] -= (s.h[i] - s.cap[i] - 2) * min(1, dt * 2) } }
        // Anything pushed well past its natural depth compacts slowly.
        for i in 0..<n where s.h[i] > s.cap[i] * 1.6 + 4 { s.h[i] -= (s.h[i] - s.cap[i] * 1.6 - 4) * min(1, dt * 0.4) }
        if melting > 0 { let k = exp(-dt * 3.5); for i in 0..<n { s.h[i] = s.h[i] * k < 0.2 ? 0 : s.h[i] * k } }
    }

    /// Wind lifts snow from exposed places, carries it downwind in hops and drops it where a crest gives shelter.
    /// Repeated, that scours the windward side, heaps snow downwind and banks it against obstacles.
    private func drift(_ s: Surface, dt: Float) {
        let force = smooth(4, 62, abs(wind))
        guard force > 0, !s.draped, s.n > 20, melting <= 0 else { return }
        let dir = wind > 0 ? 1 : -1
        func sheltered(_ i: Int) -> Bool {
            var j = i - dir, d: Float = 1
            while j >= 0, j < s.n, d <= 30 {
                if s.h[j] - s.h[i] > d * DX * 0.27 { return true }
                j -= dir; d += 1
            }
            return false
        }
        let want = Float(s.n) * force * 2.6 * dt
        var count = Int(want); if rnd(0, 1) < want - Float(count) { count += 1 }
        for _ in 0..<count {
            let i = Int.random(in: 0..<s.n)
            guard s.visible[i], s.h[i] > 1.5, !sheltered(i) else { continue }
            let w = 3, a = max(0, i - w), b = min(s.n - 1, i + w)
            var taken: Float = 0
            for j in a...b where s.visible[j] {
                let t = min(s.h[j] * 0.1, 0.16 * (1 - abs(Float(j - i)) / Float(w + 1))); s.h[j] -= t; taken += t * DX
            }
            // Some of it is lifted high enough to see as spindrift.
            if rnd(0, 1) < 0.10 + 0.2 * force {
                emit(taken, x: s.x + Float(i) * DX, y: s.top - s.h[i] - 2, vx: wind * 1.6, vy: -14 - 22 * force, spread: 10, grain: 1.6, ignore: 0)
                continue
            }
            var at = i
            for _ in 0..<5 {
                var next = at + dir * Int.random(in: 5...14)
                if next < 0 || next >= s.n { at = next; break }
                if !s.visible[next] {   // banks up against whatever is in the way, such as the side of the Dock
                    while next != at, !s.visible[next] { next -= dir }
                    at = next; break
                }
                at = next
                if sheltered(at) || rnd(0, 1) < 0.3 { break }
            }
            if at >= 0, at < s.n {
                var total: Float = 0
                for k in -w...w where at + k >= 0 && at + k < s.n { total += 1 - abs(Float(k)) / Float(w + 1) }
                for k in -w...w where at + k >= 0 && at + k < s.n { s.h[at + k] += taken * (1 - abs(Float(k)) / Float(w + 1)) / total / DX }
            } else {   // streams off the end
                emit(taken, x: dir > 0 ? s.x + s.width + 1 : s.x - 1, y: s.top - 4, vx: wind * 1.3, vy: -6, spread: 8, grain: 2, ignore: s.id)
            }
        }
    }

    private func moveLoosenedSnow(_ s: Surface, dt: Float) {
        if var a = s.avalanche {   // a crack opens and runs outward along the edge
            let run: Float = 1300 * dt
            let l0 = Int(a.left / DX), r0 = Int(a.right / DX)
            a.left -= run; a.right += run
            shed(s, Int(max(0, a.left) / DX), l0, fraction: 0.93)
            shed(s, r0 + 1, Int(a.right / DX), fraction: 0.93)
            s.avalanche = a.left <= 0 && a.right >= s.width ? nil : a
        }
        // No new positions lately: the window has stopped.
        if time - s.lastTime > 0.15 { s.vx *= 0.8; s.vy *= 0.8 }
        let speed = (s.vx * s.vx + s.vy * s.vy).squareRoot()
        if s.kind == .window, speed > 450 {   // gentle drags keep their snow; quick ones lose chunks
            let p = min(0.6, (speed - 450) / 450 * 1.1 * dt)
            var i = 0
            while i < s.n { if rnd(0, 1) < p { shed(s, i, i + 11, fraction: 0.75) }; i += 12 }
        }
    }

    // MARK: Step

    func step(dt: Float, now: Double) {
        time = now; frame &+= 1
        let t = Float(now.truncatingRemainder(dividingBy: 10_000))
        let gust = 0.55 * sin(t * 0.13) + 0.3 * sin(t * 0.37 + 1) + 0.25 * sin(t * 0.91 + 2)
        wind = windBase * (0.6 + gust)
        melting = max(0, melting - dt)
        cursorV.x *= exp(-dt * 7); cursorV.y *= exp(-dt * 7)

        for s in surfaces { moveLoosenedSnow(s, dt: dt); if snowing { drift(s, dt: dt) }; settle(s, dt: dt) }

        let cSpeed = abs(cursorV.x) + abs(cursorV.y)
        for i in flakes.indices {
            var f = flakes[i]
            let fall = 34 + f.z * 62
            let wx = wind * (0.5 + f.z) + sin(t * f.sway + f.phase) * (7 + f.z * 9)
            let k = min(1, dt * 2.2)
            f.vx += (wx - f.vx) * k; f.vy += (fall - f.vy) * k
            if cSpeed > 60, let c = cursor {   // the cursor's wake
                let ox = f.x - c.x, oy = f.y - c.y, d2 = ox * ox + oy * oy
                if d2 < 8100 {
                    let m = (1 - d2 / 8100) * min(1, dt * 9)
                    f.vx += (clampf(cursorV.x * 0.4, -500, 500) - f.vx) * m
                    f.vy += (clampf(cursorV.y * 0.4, -500, 500) - f.vy) * m
                }
            }
            let y0 = f.y
            f.x += f.vx * dt; f.y += f.vy * dt
            if f.x < screen.x - 140 { f.x += screen.w + 280 } else if f.x > screen.maxX + 140 { f.x -= screen.w + 280 }
            var gone = f.y - f.r > screen.maxY
            if !gone, f.z < 0.8, f.vy > 0, let (s, c) = landing(x: f.x, y0: y0, y1: f.y, ignore: 0, lip: f.phase < 2.2) {
                if melting <= 0 { deposit(s, at: c, volume: 4 + f.r * 2.4, spread: 4, force: false) }
                gone = true
            }
            if gone, snowing { f = newFlake(y: screen.y - rnd(4, 60)) }
            else if gone { f.y = .infinity }
            flakes[i] = f
        }
        if !snowing { flakes.removeAll { $0.y == .infinity } }

        var j = 0
        while j < powder.count {
            var p = powder[j]
            let drag = 0.7 + 2.2 / p.r
            p.vx += (wind * 0.8 - p.vx) * min(1, drag * dt)
            p.vy += (430 - p.vy * drag) * dt
            let y0 = p.y
            p.x += p.vx * dt; p.y += p.vy * dt; p.age += dt
            var gone = p.y > screen.maxY + 10 || p.age > 14 || p.x < screen.x - 60 || p.x > screen.maxX + 60
            if !gone, p.vy > 0, let (s, c) = landing(x: p.x, y0: y0, y1: p.y, ignore: p.ignore) {
                if melting <= 0 { deposit(s, at: c, volume: p.vol, spread: 2 + Int(p.r), force: true) }
                gone = true
            }
            if gone { powder[j] = powder[powder.count - 1]; powder.removeLast() } else { powder[j] = p; j += 1 }
        }
    }

    /// The highest visible snow line crossed while moving from y0 to y1 at x.
    /// Lips catch only some flakes (`lip`), so a full-height window doesn't starve everything below it.
    private func landing(x: Float, y0: Float, y1: Float, ignore: UInt32, lip: Bool = true) -> (Surface, Int)? {
        var best: (Surface, Int)? = nil, bestY = Float.infinity
        for s in surfaces {
            if y1 < s.top - 90 || y0 > s.top + 2 || x < s.x || s.id == ignore || (s.draped && !lip) { continue }
            let i = Int((x - s.x) / DX)
            if i >= s.n || !s.visible[i] { continue }
            let y = s.top + s.corner(i) - (s.draped ? 0 : s.h[i])
            if y1 >= y, y0 <= s.top + 2, y < bestY { best = (s, i); bestY = y }
        }
        return best
    }
}
