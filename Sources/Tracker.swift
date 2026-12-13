import AppKit

/// A window as the window server reports it. Coordinates are global, top-left origin.
struct WinInfo: Equatable {
    var id: UInt32
    var rect: CGRect
    var collects: Bool   // ordinary windows gather snow; panels only hide what's behind them
}

struct DesktopSnapshot {
    var windows: [WinInfo] = []   // front to back
    var dock: CGRect? = nil
    var time: Double = 0
    var serial = 0
}

/// Polls window positions on a background thread so a slow reply never drops a frame.
/// Only positions are read, never titles or contents, so no permission is needed.
final class WindowTracker {
    private let lock = NSLock()
    private var current = DesktopSnapshot()
    private var running = false
    private let dockRectFn: ((UnsafeMutablePointer<CGRect>) -> Void)?
    private let dockHiddenFn: (() -> Bool)?

    init() {
        // CoreDockGetRect is private API: the only permission-free way to get the Dock's real shape.
        let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW)
        typealias RectFn = @convention(c) (UnsafeMutablePointer<CGRect>) -> Void
        typealias BoolFn = @convention(c) () -> DarwinBoolean
        if let p = dlsym(h, "CoreDockGetRect") {
            let f = unsafeBitCast(p, to: RectFn.self); dockRectFn = { f($0) }
        } else { dockRectFn = nil }
        if let p = dlsym(h, "CoreDockGetAutoHideEnabled") {
            let f = unsafeBitCast(p, to: BoolFn.self); dockHiddenFn = { f().boolValue }
        } else { dockHiddenFn = nil }
    }

    var snapshot: DesktopSnapshot { lock.lock(); defer { lock.unlock() }; return current }

    func start() {
        guard !running else { return }
        running = true
        let t = Thread { [weak self] in
            var lastChange = 0.0
            while let self, self.running {
                autoreleasepool {
                    let now = CACurrentMediaTime()
                    var s = self.read()
                    self.lock.lock()
                    if s.windows != self.current.windows { lastChange = now }
                    s.serial = self.current.serial + 1
                    self.current = s
                    self.lock.unlock()
                    let busy = now - lastChange < 0.6 || CGEventSource.buttonState(.combinedSessionState, button: .left)
                    Thread.sleep(forTimeInterval: busy ? 1.0 / 75 : 0.1)
                }
            }
        }
        t.qualityOfService = .userInteractive
        t.start()
    }

    func stop() { running = false }

    func read() -> DesktopSnapshot {
        var snap = DesktopSnapshot()
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        snap.time = CACurrentMediaTime()
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer >= 0, layer < 20,
                  let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  let alpha = w[kCGWindowAlpha as String] as? Double, alpha > 0.1,
                  let id = w[kCGWindowNumber as String] as? UInt32,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b) else { continue }
            if (w[kCGWindowOwnerName as String] as? String) == "Dock" { continue }
            if r.width < 60 || r.height < 30 { continue }
            snap.windows.append(WinInfo(id: id, rect: r, collects: layer == 0 && r.width >= 140 && r.height >= 70))
        }
        if dockHiddenFn?() != true, let f = dockRectFn {
            var r = CGRect.zero
            f(&r)
            if r.width > 20, r.height > 20, r.height < 400 || r.width < 400 { snap.dock = r }
        }
        return snap
    }
}
