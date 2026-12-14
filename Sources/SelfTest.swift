import AppKit

/// Offscreen checks: `Snowfall --selftest <folder>` runs a made-up desktop, verifies behaviour and saves pictures.
enum SelfTest {
    /// Pushes a deep drift at a few speeds and reports the heap it makes: how tall, how steep, what's left over.
    static func heaps(_ dir: String, _ renderer: Renderer) -> [(speed: Float, peak: Float, slope: Float, rest: Float, kept: Float)] {
        var out: [(speed: Float, peak: Float, slope: Float, rest: Float, kept: Float)] = []
        for speed: Float in [60, 150, 350] {
            let sim = Sim(screen: Rect(x: 0, y: 0, w: 700, h: 260), menuBar: 0)
            sim.density = 0
            var now = 50.0, serial = 0
            let win = WinInfo(id: 7, rect: CGRect(x: 60, y: 120, width: 580, height: 130), collects: true)
            func tick() {
                now += 1.0 / 60; serial += 1
                sim.sync(DesktopSnapshot(windows: [win], dock: nil, time: now, serial: serial)); sim.step(dt: 1.0 / 60, now: now)
            }
            tick()
            let s = sim.surfaces.first { $0.id == 7 }!
            for i in 0..<s.n { s.h[i] = s.cap[i] * 0.95 }
            for _ in 0..<60 { tick() }
            func total() -> Float { sim.surfaces.reduce(0) { $0 + $1.volume } + sim.powder.reduce(0) { $0 + $1.vol } + sim.slabs.reduce(0) { $0 + $1.vol } }
            let start = total()
            var x: Float = 130, peak: Float = 0, slope: Float = 0, f = 0
            sim.moveCursor(to: (x, 112), dt: 1)
            while x < 430 {
                x += speed / 60; f += 1
                sim.moveCursor(to: (x, 112), dt: 1.0 / 60); tick()
                peak = max(peak, s.h.max()!)
                // Snow may lean on the cursor itself, so look either side of it.
                for i in 12..<(s.n - 12) where abs(s.x + Float(i) * DX - x) > 20 { slope = max(slope, abs(s.h[i + 1] - s.h[i]) / DX) }
            }
            if let i = renderer.image(sim, scale: 3) { savePNG(i, dir + "/heap-\(Int(speed)).png") }
            let kept = total() / start
            for _ in 0..<60 { tick() }   // let go
            var rest: Float = 0
            for i in 12..<(s.n - 12) { rest = max(rest, abs(s.h[i + 1] - s.h[i]) / DX) }
            out.append((speed, peak, slope, rest, kept))
        }
        return out
    }

    /// The same handling applied to fresh and to packed snow.
    static func ageing(_ dir: String, _ renderer: Renderer, _ check: (String, Bool, String) -> Void) {
        var grains: [Int] = []
        for (name, firm) in [("fresh", Float(0)), ("packed", 0.9)] {
            let sim = Sim(screen: Rect(x: 0, y: 0, w: 700, h: 420), menuBar: 0)
            sim.density = 0; sim.windBase = 4
            var now = 50.0, serial = 0
            let win = WinInfo(id: 7, rect: CGRect(x: 60, y: 110, width: 580, height: 130), collects: true)
            func tick(_ n: Int) { for _ in 0..<n {
                now += 1.0 / 60; serial += 1
                sim.sync(DesktopSnapshot(windows: [win], dock: nil, time: now, serial: serial)); sim.step(dt: 1.0 / 60, now: now)
            } }
            tick(1)
            let s = sim.surfaces.first { $0.id == 7 }!
            for i in 0..<s.n { s.h[i] = s.cap[i] * 0.95; s.firm[i] = firm }
            func total() -> Float { sim.surfaces.reduce(0) { $0 + $1.volume } + sim.powder.reduce(0) { $0 + $1.vol } + sim.slabs.reduce(0) { $0 + $1.vol } }
            func shot(_ n: String) { if let i = renderer.image(sim, scale: 3) { savePNG(i, dir + "/age-\(name)-\(n).png") } }
            tick(30); shot("a")
            sim.moveCursor(to: (120, 102), dt: 1)
            for k in 1...12 { sim.moveCursor(to: (120 + Float(k) * 14, 102), dt: 1.0 / 60); tick(1) }
            grains.append(sim.powder.count)
            tick(5); shot("b"); tick(400)
            sim.depth = 6   // room to land, so piles aren't squashed and the totals can be compared
            let before = total()
            s.avalanche = (350, 350, 145, 145, 12, 15)
            tick(16); let most = sim.slabs.count; shot("c")
            tick(26); shot("d")
            check("\(name): avalanche \(firm > 0.5 ? "breaks into slabs" : "pours as powder")", firm > 0.5 ? most > 8 : most == 0, "\(most) slabs")
            tick(120); shot("e"); tick(480)
            check("\(name): everything lands and no snow is lost", sim.slabs.isEmpty && sim.powder.count < 20 && total() > before * 0.94 && total() < before * 1.02, "\(before) -> \(total())")
            if firm == 0 {
                let d = s.volume, f0 = s.firm.reduce(0, +) / Float(s.n); tick(60 * 90)
                let f1 = s.firm.reduce(0, +) / Float(s.n)
                check("snow packs down with age", f1 > f0 + 0.2 && s.volume < d, "firmness \(f0) -> \(f1)")
            }
        }
        check("fresh snow flies more than packed snow", grains[0] > grains[1] * 3 / 2, "\(grains)")
    }

    /// A full-size window over everything, then drifts in wind.
    static func windAndLips(_ dir: String, _ renderer: Renderer, _ check: (String, Bool, String) -> Void) {
        for (name, base) in [("still", Float(0)), ("breeze", 18), ("gusty", 70)] {
            let sim = Sim(screen: Rect(x: 0, y: 0, w: 1000, h: 420), menuBar: 33)
            sim.density = 520; sim.windBase = base
            var now = 100.0, serial = 0
            let wins = [WinInfo(id: 21, rect: CGRect(x: 520, y: 33, width: 480, height: 320), collects: true),
                        WinInfo(id: 22, rect: CGRect(x: 500, y: 33, width: 500, height: 300), collects: true),
                        WinInfo(id: 23, rect: CGRect(x: 40, y: 150, width: 420, height: 160), collects: true)]
            let dock = CGRect(x: 300, y: 372, width: 400, height: 48)
            for _ in 0..<(180 * 60) {
                now += 1.0 / 60; serial += 1
                sim.sync(DesktopSnapshot(windows: wins, dock: dock, time: now, serial: serial)); sim.step(dt: 1.0 / 60, now: now)
            }
            func surf(_ id: UInt32) -> Surface { sim.surfaces.first { $0.id == id }! }
            if let i = renderer.image(sim) { savePNG(i, dir + "/wind-\(name).png") }
            // Share of the window's snow on its downwind half: 50% means no drifting.
            let s = surf(23), downwind = s.h[(s.n / 2)...].reduce(0, +) / s.h.reduce(0, +)
            let detail = String(format: "%.0f%% downwind", downwind * 100)
            if base == 0 { check("still: drifts stay even", abs(downwind - 0.5) < 0.06, detail) }
            if base == 18 { check("breeze: drifts lean downwind", downwind > 0.52, detail) }
            if base == 70 { check("gusty: snow piles up downwind", downwind > 0.6, detail) }
            check("\(name): snow remains and is sane", s.volume > 1200 && surf(2).volume > 300 && sim.surfaces.allSatisfy { $0.h.allSatisfy { $0.isFinite && $0 >= 0 && $0 < 70 } }, "")
            if base == 0 {
                check("only the front full-size window shows a lip", surf(21).volume > 500 && surf(22).visible.filter { $0 }.count <= 11, "\(surf(22).visible.filter { $0 }.count)")
                let v = surf(21).volume
                sim.moveCursor(to: (700, 36), dt: 1)
                for k in 1...40 { sim.moveCursor(to: (700 + Float(k) * 3, 36), dt: 1.0 / 60); now += 1.0 / 60; sim.step(dt: 1.0 / 60, now: now) }
                check("the cursor knocks a lip off", surf(21).volume < v * 0.85 && sim.powder.count > 10, "\(v) -> \(surf(21).volume)")
            }
        }
    }

    static func run(_ dir: String) -> Never {
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "pass" : "FAIL", name, detail); if !ok { failed += 1 } }
        let renderer = try! Renderer()
        for h in heaps(dir, renderer) {
            check("pushed at \(Int(h.speed)) pt/s, the heap stays low and rounded", h.peak < 36 && h.slope < 1.2 && h.rest < 1 && h.kept > 0.9,
                  String(format: "peak %.0f pt, steepest %.0f°, %.0f° after letting go, snow kept %.0f%%", h.peak, atan(h.slope) * 180 / .pi, atan(h.rest) * 180 / .pi, h.kept * 100))
        }
        ageing(dir, renderer, check)
        windAndLips(dir, renderer, check)
        let sim = Sim(screen: Rect(x: 0, y: 0, w: 1470, h: 956), menuBar: 33)
        sim.density = 520
        var now = 100.0, serial = 0
        var wins = [WinInfo(id: 11, rect: CGRect(x: 620, y: 260, width: 640, height: 420), collects: true),
                    WinInfo(id: 12, rect: CGRect(x: 160, y: 180, width: 700, height: 460), collects: true),
                    WinInfo(id: 13, rect: CGRect(x: 0, y: 33, width: 300, height: 800), collects: true)]
        let dock = CGRect(x: 250, y: 874, width: 970, height: 82)
        func advance(_ s: Double, _ each: ((Double) -> Void)? = nil) {
            let n = Int(s * 60)
            for k in 0..<n {
                now += 1.0 / 60; serial += 1
                each?(Double(k) / 60)
                sim.sync(DesktopSnapshot(windows: wins, dock: dock, time: now, serial: serial))
                sim.step(dt: 1.0 / 60, now: now)
            }
        }
        func surf(_ id: UInt32) -> Surface? { sim.surfaces.first { $0.id == id } }
        func shot(_ name: String) {
            guard let snow = renderer.image(sim) else { return }
            let c = CGContext(data: nil, width: 2940, height: 1912, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
            c.translateBy(x: 0, y: 1912); c.scaleBy(x: 2, y: -2)
            c.setFillColor(CGColor(red: 0.20, green: 0.29, blue: 0.40, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1470, height: 956))
            let tones: [UInt32: CGFloat] = [11: 0.97, 12: 0.16, 13: 0.9]
            for w in wins.reversed() {
                c.setShadow(offset: CGSize(width: 0, height: -10), blur: 40, color: CGColor(gray: 0, alpha: 0.5))
                c.setFillColor(CGColor(gray: tones[w.id] ?? 0.5, alpha: 1))
                c.addPath(CGPath(roundedRect: w.rect, cornerWidth: 16, cornerHeight: 16, transform: nil)); c.fillPath()
            }
            c.setShadow(offset: .zero, blur: 0); c.setFillColor(CGColor(gray: 0.75, alpha: 0.6))
            c.addPath(CGPath(roundedRect: dock, cornerWidth: 22, cornerHeight: 22, transform: nil)); c.fillPath()
            c.setFillColor(CGColor(gray: 0.1, alpha: 0.5)); c.fill(CGRect(x: 0, y: 0, width: 1470, height: 33))
            c.scaleBy(x: 1, y: -1); c.draw(snow, in: CGRect(x: 0, y: -956, width: 1470, height: 956))
            if let i = c.makeImage() { savePNG(i, dir + "/" + name + ".png") }
        }

        advance(150)
        check("snow rests on an open window", surf(11)!.volume > 2000, "\(surf(11)!.volume)")
        // The windows above shelter most of this Dock.
        check("snow rests on the Dock", surf(2)!.volume > 300, "\(surf(2)!.volume)")
        check("snow rests on the floor", surf(1)!.volume > 1500, "\(surf(1)!.volume)")
        let lip = surf(13)!
        check("a thin lip hangs on a window under the menu bar", lip.draped && lip.volume > 500 && lip.h.max()! < 13, "\(lip.volume), deepest \(lip.h.max()!)")
        let hidden = surf(12)!   // window 11 is in front, but starts lower, so 12's top is fully visible
        check("a window in front doesn't hide a higher edge", hidden.visible.allSatisfy { $0 })
        check("no impossible depths", sim.surfaces.allSatisfy { $0.h.allSatisfy { $0.isFinite && $0 >= 0 && $0 < 80 } })
        shot("1-settled")
        func marked(_ r: CGRect) -> Int {   // pixels with any snow inside r
            let i = renderer.image(sim, scale: 1)!, data = i.dataProvider!.data! as Data
            var n = 0
            for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) where data[y * i.bytesPerRow + x * 4 + 3] > 0 { n += 1 } }
            return n
        }
        let inside = wins[0].rect.insetBy(dx: 1, dy: 18)  // below the corners, where its own drift curves down
        let loose = sim.powder; sim.powder = []
        check("no flakes over the active window", marked(inside) == 0, "\(marked(inside)) px")
        check("flakes still fall elsewhere", marked(wins[2].rect) > 100)
        sim.keepActiveClear = false
        check("the menu switch brings them back", marked(inside) > 0)
        sim.keepActiveClear = true; sim.powder = loose

        // Plough slowly, then flick.
        let pathBefore = surf(11)!.h[150..<185].reduce(0, +) / 35
        let before = surf(11)!.volume + sim.powder.reduce(0) { $0 + $1.vol }
        sim.moveCursor(to: (900, 253), dt: 1)
        for k in 1...60 { sim.moveCursor(to: (900 + Float(k) * 2, 253), dt: 1.0 / 60); now += 1.0 / 60; sim.step(dt: 1.0 / 60, now: now) }
        let after = surf(11)!.volume + sim.powder.reduce(0) { $0 + $1.vol }
        let pathAfter = surf(11)!.h[150..<185].reduce(0, +) / 35   // a little powder settles back in
        check("ploughing clears a path", pathAfter < pathBefore * 0.55, "\(pathBefore) -> \(pathAfter) deep")
        check("ploughing keeps most of the snow", abs(after - before) < before * 0.1, "\(before) -> \(after)")
        sim.moveCursor(to: (300, 120), dt: 1)
        sim.moveCursor(to: (300, 172), dt: 1)
        let p0 = sim.powder.count
        for k in 1...9 { sim.moveCursor(to: (300 + Float(k) * 30, 172), dt: 1.0 / 60); now += 1.0 / 60; sim.step(dt: 1.0 / 60, now: now) }
        check("a flick throws powder", sim.powder.count > p0 + 30, "\(sim.powder.count - p0) grains")
        advance(0.1); shot("2-cursor")

        // A gentle drag keeps snow; a shake brings it down.
        let v0 = surf(11)!.volume, x0 = wins[0].rect.origin.x
        advance(1) { wins[0].rect.origin.x = x0 + $0 * 150 }
        check("a gentle drag keeps the snow", surf(11)!.volume > v0 * 0.9, "\(v0) -> \(surf(11)!.volume)")
        let x1 = wins[0].rect.origin.x
        advance(0.75) { wins[0].rect.origin.x = x1 + sin($0 * 22) * 70 }
        shot("3-avalanche")
        check("a shake starts an avalanche", surf(11)!.volume < v0 * 0.35, "\(v0) -> \(surf(11)!.volume)")

        // Closing a window drops its snow; switching Spaces doesn't.
        let keep = wins[1]; advance(40)
        let v1 = surf(12)!.volume; sim.lastSpaceChange = now; wins.remove(at: 1); advance(0.5)
        check("another Space: snow isn't dropped", surf(12) == nil && sim.powder.count < 50, "\(sim.powder.count) loose")
        wins.insert(keep, at: 1); advance(0.1)
        check("and it's back on return", abs((surf(12)?.volume ?? 0) - v1) < v1 * 0.1)
        advance(2); let p1 = sim.powder.count; wins.remove(at: 1); advance(0.4)
        check("closing drops the snow", sim.powder.count > p1 + 60, "\(sim.powder.count) loose")
        advance(10); check("loose snow comes to rest", sim.powder.count < 60, "\(sim.powder.count) left")
        sim.snowing = false; advance(40)
        check("pausing: falling snow finishes, no more appears", sim.flakes.isEmpty, "\(sim.flakes.count) left")
        func resting() -> Float { sim.surfaces.reduce(0) { $0 + $1.volume } }
        let r0 = resting(); advance(120)
        check("pausing: settled snow stays", r0 > 1000 && abs(resting() - r0) < r0 * 0.02, "\(r0) -> \(resting())")
        sim.snowing = true; advance(30)
        check("resuming brings snowfall back", sim.flakes.count > 500 && resting() > r0)
        sim.melting = 2; advance(1.9)
        check("melting clears it", sim.surfaces.allSatisfy { $0.volume < 1 })

        sim.density = 1100; advance(60)
        let t = CACurrentMediaTime(); advance(5); print(String(format: "sim cost %.3f ms/frame (blizzard)", (CACurrentMediaTime() - t) * 1000 / 300))
        exit(failed == 0 ? 0 : 1)
    }
}
