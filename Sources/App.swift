import AppKit
import IOKit.ps
import QuartzCore

/// One transparent, click-through window per display, each with its own snow.
final class Overlay {
    let window: NSWindow, layer = CAMetalLayer(), sim: Sim, scale: CGFloat

    init(screen: NSScreen, device: MTLDevice) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let f = screen.frame
        scale = screen.backingScaleFactor
        sim = Sim(screen: Rect(x: Float(f.minX), y: Float(primaryHeight - f.maxY), w: Float(f.width), h: Float(f.height)),
                  menuBar: Float(max(f.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)))
        window = NSWindow(contentRect: f, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        // Just above the Dock, below the menu bar and open menus.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        // Transient: hidden in Mission Control, where windows aren't where they claim to be.
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]
        let v = NSView(frame: CGRect(origin: .zero, size: f.size))
        layer.device = device; layer.pixelFormat = .bgra8Unorm; layer.isOpaque = false
        layer.framebufferOnly = true; layer.contentsScale = scale
        layer.frame = v.bounds
        layer.drawableSize = CGSize(width: f.width * scale, height: f.height * scale)
        layer.allowsNextDrawableTimeout = true
        v.layer = layer; v.wantsLayer = true
        window.contentView = v
        window.setFrame(f, display: false)
        window.orderFrontRegardless()
    }
}

struct Choice { let name: String, value: Float }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let amounts = [Choice(name: "Light", value: 120), Choice(name: "Steady", value: 260), Choice(name: "Heavy", value: 520), Choice(name: "Blizzard", value: 1100)]
    static let winds = [Choice(name: "Still", value: 3), Choice(name: "Breeze", value: 18), Choice(name: "Gusty", value: 70)]
    static let depths = [Choice(name: "Dusting", value: 0.35), Choice(name: "Drifts", value: 1), Choice(name: "Deep", value: 1.8)]

    private var status: NSStatusItem!
    private var overlays: [Overlay] = []
    private var renderer: Renderer!
    private let tracker = WindowTracker()
    private var link: CADisplayLink?
    private var lastFrame = 0.0, lastSerial = 0, lastPowerCheck = -100.0
    private var onBattery = false, asleep = false
    private let defaults = UserDefaults.standard
    private var paused = false
    // Live check (development)
    var checkSeconds: Double? = nil, checkPath = ""
    private var startTime = 0.0, frames = 0, worst = 0.0, busy = 0.0

    private func index(_ key: String, _ fallback: Int, _ count: Int) -> Int {
        let v = defaults.object(forKey: key) as? Int ?? fallback
        return v >= 0 && v < count ? v : fallback
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        do { renderer = try Renderer() } catch {
            let a = NSAlert(error: error); a.runModal(); NSApp.terminate(nil); return
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Snowfall")
        icon?.isTemplate = true
        status.button?.image = icon
        let menu = NSMenu(); menu.delegate = self; status.menu = menu

        let wc = NSWorkspace.shared.notificationCenter
        wc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            let t = CACurrentMediaTime(); self?.overlays.forEach { $0.sim.lastSpaceChange = t }
        }
        wc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.asleep = true; self?.updateRunning() }
        wc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.asleep = false; self?.updateRunning() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.screensChanged() }

        startTime = CACurrentMediaTime()
        rebuild()
    }

    private func screensChanged() {
        // The Dock resizing also posts this, so only start over when the displays really differ.
        let same = overlays.count == NSScreen.screens.count && zip(overlays, NSScreen.screens).allSatisfy {
            $0.window.frame == $1.frame && $0.scale == $1.backingScaleFactor
        }
        if !same { rebuild() }
    }

    private func rebuild() {
        link?.invalidate(); link = nil
        overlays.forEach { $0.window.close() }
        overlays = NSScreen.screens.map { Overlay(screen: $0, device: renderer.device) }
        applySettings()
        updateRunning()
    }

    private func updateRunning() {
        let run = !asleep && !overlays.isEmpty
        if run {
            tracker.start()
            if link == nil, let v = overlays.first?.window.contentView {
                link = v.displayLink(target: self, selector: #selector(tick(_:)))
                link?.add(to: .main, forMode: .common)
                lastFrame = 0
            }
            applyFrameRate()
        } else { link?.invalidate(); link = nil; tracker.stop() }
    }

    private func applyFrameRate() {
        let fps: Float = onBattery ? 30 : 60
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
    }

    private func applySettings() {
        let a = Self.amounts[index("amount", 1, 4)].value * (onBattery ? 0.5 : 1)
        let w = Self.winds[index("wind", 1, 3)].value, d = Self.depths[index("depth", 1, 3)].value
        let over = defaults.bool(forKey: "snowOverActive")
        for o in overlays { o.sim.snowing = !paused; o.sim.keepActiveClear = !over; o.sim.density = a; o.sim.windBase = w; if o.sim.depth != d { o.sim.depth = d } }
    }

    private func checkPower(_ now: Double) {
        guard now - lastPowerCheck > 10 else { return }
        lastPowerCheck = now
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let b = type == kIOPMBatteryPowerKey || ProcessInfo.processInfo.isLowPowerModeEnabled
        if b != onBattery { onBattery = b; applySettings(); applyFrameRate() }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        checkPower(now)
        let real = lastFrame == 0 ? 1.0 / 60 : now - lastFrame
        let dt = Float(min(real, 1.0 / 20))
        lastFrame = now

        let snap = tracker.snapshot
        let fresh = snap.serial != lastSerial; lastSerial = snap.serial
        let m = NSEvent.mouseLocation, primary = NSScreen.screens.first?.frame.height ?? 0
        let cursor = (x: Float(m.x), y: Float(primary - m.y))
        for o in overlays {
            // Not shown (a full-screen app, for instance): don't simulate or draw.
            guard o.window.isOnActiveSpace, o.window.occlusionState.contains(.visible) else { continue }
            if fresh { o.sim.sync(snap) }
            o.sim.moveCursor(to: cursor, dt: Float(max(real, 0.001)))
            o.sim.step(dt: dt, now: now)
            autoreleasepool {
                if let d = o.layer.nextDrawable() { renderer.draw(o.sim, to: d.texture, scale: Float(o.scale), drawable: d) }
            }
        }
        frames += 1
        if now - startTime > 2 { worst = max(worst, real) }
        busy += CACurrentMediaTime() - now
        if let s = checkSeconds, now - startTime > s { finishCheck(now - startTime) }
    }

    private func finishCheck(_ elapsed: Double) {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        let cpu = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        print(String(format: "fps %.1f  worst frame %.1f ms  main thread %.2f ms/frame  cpu %.1f%%  battery %@", Double(frames) / elapsed, worst * 1000, busy / Double(frames) * 1000, cpu / elapsed * 100, onBattery ? "yes" : "no"))
        for s in overlays.flatMap({ $0.sim.surfaces }) {
            print(s.kind, "x", s.x, "top", s.top, "w", s.width, "headroom", s.headroom, "visible", s.visible.filter { $0 }.count * 2, "mean depth", s.h.reduce(0, +) / Float(s.n))
        }
        if let o = overlays.first, let i = renderer.image(o.sim) { savePNG(i, checkPath) }
        NSApp.terminate(nil)
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ sel: Selector, key: String = "", on: Bool = false, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.target = self; i.state = on ? .on : .off; i.tag = tag; return i
        }
        func group(_ title: String, _ choices: [Choice], _ key: String, _ fallback: Int) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: ""), sub = NSMenu()
            let cur = index(key, fallback, choices.count)
            for (n, c) in choices.enumerated() {
                let i = item(c.name, #selector(choose(_:)), on: n == cur, tag: n)
                i.representedObject = key; sub.addItem(i)
            }
            parent.submenu = sub; menu.addItem(parent)
        }
        menu.addItem(item(paused ? "Resume Snowfall" : "Pause Snowfall", #selector(togglePause)))
        menu.addItem(item("Melt Snow", #selector(melt)))
        menu.addItem(.separator())
        group("Snowfall", Self.amounts, "amount", 1)
        group("Wind", Self.winds, "wind", 1)
        group("Depth", Self.depths, "depth", 1)
        menu.addItem(item("Snow Over Active Window", #selector(toggleOver), on: defaults.bool(forKey: "snowOverActive")))
        menu.addItem(.separator())
        menu.addItem(item("Quit Snowfall", #selector(quit), key: "q"))
    }

    @objc private func choose(_ i: NSMenuItem) {
        guard let key = i.representedObject as? String else { return }
        defaults.set(i.tag, forKey: key); applySettings()
    }
    @objc private func toggleOver() { defaults.set(!defaults.bool(forKey: "snowOverActive"), forKey: "snowOverActive"); applySettings() }
    @objc private func togglePause() { paused.toggle(); applySettings() }
    @objc private func melt() { overlays.forEach { $0.sim.melting = 2 } }
    @objc private func quit() { NSApp.terminate(nil) }
}

func savePNG(_ i: CGImage, _ path: String) {
    try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}
