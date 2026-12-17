// hz: list or switch the main display's refresh rate for this login session only, and switch back.
//   hz list | hz set <rate> | hz restore     (set saves the current mode id in /tmp/hz-original first)
import CoreGraphics
import Foundation

let display = CGMainDisplayID()
let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
let modes = (CGDisplayCopyAllDisplayModes(display, opts) as? [CGDisplayMode]) ?? []
let current = CGDisplayCopyDisplayMode(display)!
let saved = "/tmp/hz-original"
func describe(_ m: CGDisplayMode) -> String { "\(m.ioDisplayModeID)\t\(m.width)x\(m.height)\t\(m.pixelWidth)x\(m.pixelHeight)\t\(m.refreshRate) Hz" }
func apply(_ m: CGDisplayMode) {
    var cfg: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&cfg)
    CGConfigureDisplayWithDisplayMode(cfg, display, m, nil)
    let err = CGCompleteDisplayConfiguration(cfg, .forSession)
    print(err == .success ? "now \(describe(CGDisplayCopyDisplayMode(display)!))" : "failed: \(err.rawValue)")
}
switch CommandLine.arguments.dropFirst().first {
case "list":
    print("current \(describe(current))")
    for m in modes where m.width == current.width && m.height == current.height { print(describe(m)) }
case "set":
    let rate = Double(CommandLine.arguments[2])!
    guard let m = modes.first(where: { $0.width == current.width && $0.height == current.height &&
        $0.pixelWidth == current.pixelWidth && abs($0.refreshRate - rate) < 0.5 }) else { print("no \(rate) Hz mode"); exit(1) }
    if !FileManager.default.fileExists(atPath: saved) { try! "\(current.ioDisplayModeID)".write(toFile: saved, atomically: true, encoding: .utf8) }
    apply(m)
case "restore":
    guard let id = (try? String(contentsOfFile: saved, encoding: .utf8)).flatMap({ Int32($0) }),
          let m = modes.first(where: { $0.ioDisplayModeID == id }) else { print("nothing saved"); exit(1) }
    apply(m)
    try? FileManager.default.removeItem(atPath: saved)
default:
    print("usage: hz list | set <rate> | restore")
}
