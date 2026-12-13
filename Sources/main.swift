import AppKit

let args = CommandLine.arguments
if args.count > 2, args[1] == "--selftest" { SelfTest.run(args[2]) }
let app = NSApplication.shared
let delegate = AppDelegate()
if args.count > 3, args[1] == "--check" { delegate.checkSeconds = Double(args[2]); delegate.checkPath = args[3] }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
