import AppKit

/// Offscreen checks: `Snowfall --selftest <folder>` runs a made-up desktop, verifies behaviour and saves pictures.
enum SelfTest {
    static func run(_ dir: String) -> Never {
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print(ok ? "pass" : "FAIL", name, detail); if !ok { failed += 1 } }
        let renderer = try! Renderer()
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
        check("none on a window under the menu bar", surf(13)!.volume < 1, "\(surf(13)!.volume)")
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
