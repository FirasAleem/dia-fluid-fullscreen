// fscap: records the main display with ScreenCaptureKit around a synthetic key press and measures the
// fullscreen transition of the benchmark clip (bench/media). Every complete SCStream frame is one display
// update, so its displayTime is a real presentation timestamp.
//
//   fscap place <bundle-id> x y w h          move/resize the app's focused window (AX, top-left origin)
//   fscap key <combo>                        post one key combo, e.g. f, esc, cmd+ctrl+f, or dblclick:x,y
//   fscap run --key f [--pre 0.6] [--post 2.2] [--clip 1920x1080] [--movie out.mov] [--json out.json]
//             [--then esc --gap 2.5]         press, wait, optionally press again (exit) in the same recording
import AVFoundation
import AppKit
import ApplicationServices
import CoreMedia
import Foundation
import ScreenCaptureKit

// MARK: keys

let keyCodes: [String: CGKeyCode] = ["f": 3, "esc": 53, "p": 35, "g": 5, "space": 49, "return": 36, "k": 40, "r": 15, "w": 13, "t": 17, "l": 37, "q": 12, "down": 125, "up": 126, "x": 7]

// Every synthetic event is refused unless FSCAP_APP (a bundle id) is frontmost, so a test key can never
// land in a window the user is working in.
// A notification banner or alert can be reported frontmost without taking key focus; keys then go straight to
// the target's process (postToPid), so they still cannot land anywhere else. Clicks always need the target in front.
var targetPid: pid_t?
func requireFront(allowBanner: Bool = false) {
    guard let want = ProcessInfo.processInfo.environment["FSCAP_APP"] else { fatalError("set FSCAP_APP") }
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    // FSCAP_TITLE: the target's focused window title must contain it (e.g. the bench tab's title), so input never
    // lands in another tab of a browser the user also uses.
    if let need = ProcessInfo.processInfo.environment["FSCAP_TITLE"],
       let app = NSRunningApplication.runningApplications(withBundleIdentifier: want).first {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var win: CFTypeRef?, title: CFTypeRef?
        AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win)
        if let win { AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) }
        let t = (title as? String) ?? ""
        if !t.contains(need) {
            FileHandle.standardError.write("refusing input: focused window is \"\(t)\", want \"\(need)\"\n".data(using: .utf8)!); exit(3)
        }
    }
    if front == want { targetPid = nil; return }
    if allowBanner, front == "com.apple.UserNotificationCenter",
       let app = NSRunningApplication.runningApplications(withBundleIdentifier: want).first {
        targetPid = app.processIdentifier
        return
    }
    FileHandle.standardError.write("refusing input: front is \(front ?? "nil"), want \(want)\n".data(using: .utf8)!); exit(3)
}

// Returns the time the first event was posted: after the input guard, whose first Accessibility query from a new
// process takes ~45 ms and is not part of the app's response.
@discardableResult func postClick(_ pt: CGPoint, count: Int = 1) -> Double {
    requireFront()
    let at = now()
    for n in 1...count {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pt, mouseButton: .left)!
            e.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            e.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }
    return at
}

// A key combo, or "dblclick:x,y[>x2,y2]" (screen points, top-left origin) where a page toggles fullscreen on a
// double-click; ">x2,y2" then moves the pointer there (off the video, so its native controls stay hidden).
@discardableResult func postKey(_ combo: String) -> Double {
    if combo.hasPrefix("dblclick:") {
        let pts = combo.dropFirst(9).split(separator: ">").map { $0.split(separator: ",").map { Double($0)! } }
        let at = postClick(CGPoint(x: pts[0][0], y: pts[0][1]), count: 2)
        if pts.count > 1 {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: pts[1][0], y: pts[1][1]), mouseButton: .left)!.post(tap: .cghidEventTap)
        }
        return at
    }
    requireFront(allowBanner: true)
    var flags: CGEventFlags = []
    var key = combo
    for part in combo.split(separator: "+").map(String.init) {
        switch part {
        case "cmd": flags.insert(.maskCommand)
        case "ctrl": flags.insert(.maskControl)
        case "shift": flags.insert(.maskShift)
        case "alt": flags.insert(.maskAlternate)
        default: key = part
        }
    }
    guard let code = keyCodes[key] else { fatalError("unknown key \(key)") }
    let src = CGEventSource(stateID: .hidSystemState)
    let at = now()
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
        e.flags = flags
        if let pid = targetPid { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
        usleep(20_000)  // a process that exits right after posting can lose the events
    }
    return at
}

// MARK: AX window placement

func place(_ bundle: String, _ r: CGRect) {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
        fatalError("\(bundle) not running")
    }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    var win: CFTypeRef?
    if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) != .success {
        var wins: CFTypeRef?
        AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &wins)
        guard let first = (wins as? [AXUIElement])?.first else { fatalError("no window") }
        win = first
    }
    var p = r.origin, s = r.size
    AXUIElementSetAttributeValue(win as! AXUIElement, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
    AXUIElementSetAttributeValue(win as! AXUIElement, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
}

// MARK: time

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
func machSeconds(_ t: UInt64) -> Double { Double(t) * Double(timebase.numer) / Double(timebase.denom) / 1e9 }
func now() -> Double { machSeconds(mach_absolute_time()) }

// MARK: per-frame analysis

struct FrameSample: Codable {
    var t: Double             // display time, seconds relative to the first key press
    var visible: Bool         // clip's magenta border found
    var x = 0.0, y = 0.0, w = 0.0, h = 0.0   // clip rectangle in capture pixels
    var code = -1             // decoded frame number, -1 if unreadable
    var center: [Int] = []    // mean RGB of the central 20% of the screen (placeholder colour)
    var changed = 0.0         // fraction of sampled pixels that changed since the previous frame
}

final class Analyzer {
    let clipW: Double, clipH: Double
    var prev: [UInt8] = []
    init(clipW: Double, clipH: Double) { self.clipW = clipW; self.clipH = clipH }

    func analyze(_ pb: CVPixelBuffer, t: Double) -> FrameSample {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        var minX = W, minY = H, maxX = -1, maxY = -1, n = 0
        let step = 2
        var sig = [UInt8](); sig.reserveCapacity((W / 8) * (H / 8))
        var changed = 0
        for y in stride(from: 0, to: H, by: step) {
            let row = p + y * bpr
            for x in stride(from: 0, to: W, by: step) {
                let b = row[x * 4], g = row[x * 4 + 1], r = row[x * 4 + 2]
                if r > 190 && b > 190 && g < 90 {
                    n += 1
                    if x < minX { minX = x }; if x > maxX { maxX = x }
                    if y < minY { minY = y }; if y > maxY { maxY = y }
                }
                if x % 8 == 0 && y % 8 == 0 { sig.append(UInt8((Int(r) + Int(g) * 2 + Int(b)) / 4)) }
            }
        }
        if prev.count == sig.count {
            for i in 0..<sig.count where abs(Int(sig[i]) - Int(prev[i])) > 12 { changed += 1 }
        }
        prev = sig
        var s = FrameSample(t: t, visible: false)
        s.changed = sig.isEmpty ? 0 : Double(changed) / Double(sig.count)
        // Centre colour.
        var acc = [0, 0, 0], cnt = 0
        for y in stride(from: H * 4 / 10, to: H * 6 / 10, by: 6) {
            for x in stride(from: W * 4 / 10, to: W * 6 / 10, by: 6) {
                let o = y * bpr + x * 4; acc[0] += Int(p[o + 2]); acc[1] += Int(p[o + 1]); acc[2] += Int(p[o]); cnt += 1
            }
        }
        s.center = acc.map { $0 / max(cnt, 1) }
        // A border needs pixels on all four sides; demand a sane rectangle.
        let bw = maxX - minX, bh = maxY - minY
        guard n > 200, bw > 40, bh > 30 else { return s }
        s.visible = true
        s.x = Double(minX); s.y = Double(minY); s.w = Double(bw); s.h = Double(bh)
        // Barcode cells, positioned as gen.swift draws them.
        let sc = min(clipW, clipH) / 1080, border = 32 * sc
        let bx = border * 2, bwid = clipW - border * 4, by = border * 1.5 + 24 * sc
        var code = 0, ok = true
        for bit in 0..<16 {
            let cx = bx + bwid * (Double(bit) + 0.5) / 16, cy = by
            let px = Int(Double(minX) + cx / clipW * Double(bw)), py = Int(Double(minY) + cy / clipH * Double(bh))
            guard px >= 0, px < W, py >= 0, py < H else { ok = false; break }
            let o = py * bpr + px * 4
            let lum = (Int(p[o]) + Int(p[o + 1]) + Int(p[o + 2])) / 3
            if lum > 170 { code |= 1 << (15 - bit) } else if lum > 70 { ok = false }
        }
        s.code = ok ? code : -1
        return s
    }
}

// MARK: recorder

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let analyzer: Analyzer
    var t0 = Double.infinity
    var samples: [FrameSample] = []
    var audio: [(t: Double, rms: Double)] = []
    var writer: AVAssetWriter?
    var input: AVAssetWriterInput?
    var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    var started = false   // the movie starts at the first frame, so movie time = sample.t - samples[0].t
    let lock = NSLock()

    init(analyzer: Analyzer) { self.analyzer = analyzer }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio { handleAudio(sb); return }
        guard type == .screen,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let display = (atts.first?[.displayTime] as? UInt64).map(machSeconds) ?? now()
        lock.lock(); defer { lock.unlock() }
        var s = analyzer.analyze(pb, t: display)
        s.t = display  // absolute for now; made relative when written
        samples.append(s)
        if let w = writer, !started { w.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb)); started = true }
        if let input, let adaptor, input.isReadyForMoreMediaData {
            adaptor.append(pb, withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sb))
        }
    }

    func handleAudio(_ sb: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sb),
              let fmt = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else { return }
        var len = 0; var ptr: UnsafeMutablePointer<CChar>?
        CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
        guard let ptr, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return }
        let floats = UnsafeRawPointer(ptr).assumingMemoryBound(to: Float.self)
        // Non-interleaved: first channel occupies the first len/channels bytes.
        let frames = len / 4 / Int(max(asbd.mChannelsPerFrame, 1))
        let start = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        let win = Int(asbd.mSampleRate / 200)  // 5 ms windows
        lock.lock(); defer { lock.unlock() }
        var i = 0
        while i + win <= frames {
            var sum = 0.0
            for j in i..<(i + win) { let v = Double(floats[j]); sum += v * v }
            audio.append((start + Double(i) / asbd.mSampleRate, (sum / Double(win)).squareRoot()))
            i += win
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { FileHandle.standardError.write("stream stopped: \(error)\n".data(using: .utf8)!) }
}

// MARK: report

struct Report: Codable {
    var label: String
    var clip: [Double]
    var refreshHz: Double
    var captureSize: [Int]
    var presses: [Double]
    var t0Mach: Double             // absolute mach seconds of the first press, to line up with probe logs
    var samples: [FrameSample]
    var audioGaps: [[Double]]      // [start, duration] relative to first press, RMS below 20% of median for >= 10 ms
    var audioCoverage: Double
}

func run(_ opts: [String: String]) async throws {
    let clip = (opts["clip"] ?? "1920x1080").split(separator: "x").map { Double($0)! }
    let pre = Double(opts["pre"] ?? "0.6")!, post = Double(opts["post"] ?? "2.2")!
    let gap = Double(opts["gap"] ?? "2.5")!
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let display = content.displays.first { $0.displayID == CGMainDisplayID() }!
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let cfg = SCStreamConfiguration()
    let scale = Int(opts["scale"] ?? "1")!
    cfg.width = display.width * scale; cfg.height = display.height * scale
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: 240)
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    cfg.colorSpaceName = CGColorSpace.sRGB
    cfg.queueDepth = 8
    cfg.showsCursor = false
    cfg.capturesAudio = true
    cfg.sampleRate = 48000
    cfg.channelCount = 1
    cfg.excludesCurrentProcessAudio = true
    let rec = Recorder(analyzer: Analyzer(clipW: clip[0], clipH: clip[1]))
    if let movie = opts["movie"] {
        try? FileManager.default.removeItem(atPath: movie)
        let w = try AVAssetWriter(outputURL: URL(fileURLWithPath: movie), fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: cfg.width, AVVideoHeightKey: cfg.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 40_000_000]])
        input.expectsMediaDataInRealTime = true
        w.add(input)
        rec.writer = w; rec.input = input
        rec.adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        w.startWriting()
    }
    let stream = SCStream(filter: filter, configuration: cfg, delegate: rec)
    let q = DispatchQueue(label: "cap", qos: .userInteractive)
    try stream.addStreamOutput(rec, type: .screen, sampleHandlerQueue: q)
    try stream.addStreamOutput(rec, type: .audio, sampleHandlerQueue: DispatchQueue(label: "aud"))
    try await stream.startCapture()
    try await Task.sleep(for: .seconds(pre))
    var presses: [Double] = []
    presses.append(postKey(opts["key"] ?? "f"))
    if let then = opts["then"] {
        try await Task.sleep(for: .seconds(gap))
        presses.append(postKey(then))
    }
    try await Task.sleep(for: .seconds(post))
    try await stream.stopCapture()
    if let w = rec.writer { rec.input?.markAsFinished(); await w.finishWriting() }
    let t0 = presses[0]
    rec.lock.lock()
    var samples = rec.samples
    for i in samples.indices { samples[i].t -= t0 }
    // Audio gaps.
    let host0 = t0
    let rms = rec.audio.map { (t: $0.t - host0, r: $0.rms) }
    var gaps: [[Double]] = []
    let sorted = rms.map(\.r).sorted()
    let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    var start: Double?
    for a in rms {
        if a.r < median * 0.2 { if start == nil { start = a.t } } else if let s = start {
            if a.t - s >= 0.010 { gaps.append([s, a.t - s]) }
            start = nil
        }
    }
    rec.lock.unlock()
    let hz = Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
    let report = Report(label: opts["label"] ?? "", clip: clip, refreshHz: hz, captureSize: [cfg.width, cfg.height],
                        presses: presses.map { $0 - t0 }, t0Mach: t0, samples: samples, audioGaps: gaps,
                        audioCoverage: rms.isEmpty ? 0 : (rms.last!.t - rms.first!.t))
    let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
    let data = try enc.encode(report)
    if let path = opts["json"] { try data.write(to: URL(fileURLWithPath: path)) } else { FileHandle.standardOutput.write(data) }
}

// MARK: main

let argv = Array(CommandLine.arguments.dropFirst())
switch argv.first {
case "place":
    place(argv[1], CGRect(x: Double(argv[2])!, y: Double(argv[3])!, width: Double(argv[4])!, height: Double(argv[5])!))
case "key":
    postKey(argv[1])
case "click":
    postClick(CGPoint(x: Double(argv[1])!, y: Double(argv[2])!))
case "run":
    var opts: [String: String] = [:]
    var i = 1
    while i < argv.count { opts[String(argv[i].dropFirst(2))] = argv[i + 1]; i += 2 }
    let sem = DispatchSemaphore(value: 0)
    Task { do { try await run(opts) } catch { print("error: \(error)") }; sem.signal() }
    sem.wait()
default:
    print("usage: fscap place|key|run …")
}
