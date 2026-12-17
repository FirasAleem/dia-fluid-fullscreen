// FluidRef: a controlled AppKit + AVFoundation playground for native fullscreen transitions.
// The window looks like a browser page (sidebar strip, light page, a video rectangle). Press f to toggle
// native fullscreen, k/p to pause/play. The transition architecture comes from the first argument:
//
//   default    AppKit's own animation (window snapshots crossfaded while the window grows)
//   frame      custom animation that interpolates the window frame (mpv / VLC style)
//   transform  custom animation: window jumps to its final frame at once, the video layer starts with the
//              inverse transform of where it was and animates to identity; black backdrop fades in
//   zoomclip   as transform, plus a clip mask that starts at the old video rect (WebKit style)
//   overlay    the Dia design: a transparent child window above the real one shows a second view of the video
//              (here another AVPlayerLayer; in Dia a CALayerHost mirror) and animates it with a black backdrop,
//              while the real window sits at alpha 0 at its final frame. The overlay is resized by 1 pt each frame
//              so the window server keeps compositing it during the Space transition.
//   pre        WebKit ordering: the window takes its final fullscreen frame *before* toggleFullScreen, with the
//              inverse transform already applied (speed 0), so AppKit never resizes it mid-transition; the
//              callback only starts the prepared animation. Exit animates inside the fullscreen-sized window
//              and swaps to the windowed frame once AppKit reports the exit.
//
// Options: --duration <s> (0 = AppKit's), --curve ease|webkit|spring, --clip <path to mp4>
import AVFoundation
import AppKit
import QuartzCore

let args = CommandLine.arguments
func opt(_ name: String, _ fallback: String) -> String {
    if let i = args.firstIndex(of: "--\(name)"), i + 1 < args.count { return args[i + 1] }
    return fallback
}
let mode = args.count > 1 && !args[1].hasPrefix("--") ? args[1] : "transform"
let fixedDuration = Double(opt("duration", "0"))!
let curve = opt("curve", "webkit")
let overlayLevel = Int(opt("level", "3"))!                // overlay floating level (3 floating, 101 pop-up, 1000 screen saver)
let overlayKind = opt("overlay", "child")             // overlay mode: child | listed (also returned to AppKit) | floating
let nudge = opt("nudge", "none")                     // per-frame push during a transition: display|frame|flush|none
let keepOpaque = args.contains("--opaque")          // pre mode: do not make the window transparent
let videoWidth = CGFloat(Double(opt("vw", "800"))!)
let clipPath = opt("clip", FileManager.default.currentDirectoryPath + "/bench/media/out/landscape-60.mp4")

func timing() -> CAMediaTimingFunction {
    switch curve {
    case "ease": return CAMediaTimingFunction(name: .easeInEaseOut)
    default: return CAMediaTimingFunction(controlPoints: 0.25, 0, 0, 1)  // WebKit's curve for < 0.8 s
    }
}

/// Builds the animation for one property. `spring` is critically damped and keeps the requested duration.
func animation(_ key: String, from: Any, to: Any, duration: Double) -> CAAnimation {
    if curve == "spring" {
        let a = CASpringAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to
        a.mass = 1; a.damping = 2 * sqrt(a.stiffness * a.mass)  // critical damping
        a.stiffness = pow(2 * Double.pi / (duration * 0.9), 2)   // settles visibly within duration
        a.damping = 2 * sqrt(a.stiffness)
        a.duration = duration
        a.fillMode = .both; a.isRemovedOnCompletion = true
        return a
    }
    let a = CABasicAnimation(keyPath: key)
    a.fromValue = from; a.toValue = to
    a.duration = duration; a.timingFunction = timing()
    a.fillMode = .both; a.isRemovedOnCompletion = true
    return a
}

final class PageView: NSView {
    let player: AVPlayer
    let videoHost = NSView()        // positioned by layout(); its layer hosts the AVPlayerLayer
    let playerLayer: AVPlayerLayer
    let backdrop = CALayer()        // black fullscreen backdrop
    var fullscreenLayout = false

    init(player: AVPlayer) {
        self.player = player
        playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.957, green: 0.957, blue: 0.949, alpha: 1).cgColor
        backdrop.backgroundColor = NSColor.black.cgColor
        backdrop.opacity = 0
        layer?.addSublayer(backdrop)
        videoHost.wantsLayer = true
        videoHost.layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        videoHost.layer?.addSublayer(playerLayer)
        addSubview(videoHost)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// Where the video sits: a "page" rectangle in a window, or aspect-fit to the whole view.
    func videoRect(fullscreen: Bool, in bounds: NSRect) -> NSRect {
        if fullscreen {
            let w = min(bounds.width, bounds.height * 16 / 9)
            let h = w * 9 / 16
            return NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        }
        return NSRect(x: 318 + 48, y: 90, width: videoWidth, height: videoWidth * 9 / 16)
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        videoHost.frame = videoRect(fullscreen: fullscreenLayout, in: bounds)
        playerLayer.frame = videoHost.bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !fullscreenLayout else { return }
        NSColor(calibratedRed: 0.22, green: 0.2, blue: 0.27, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 318, height: bounds.height).fill()   // sidebar
        NSColor(calibratedRed: 0.2, green: 0.6, blue: 0.4, alpha: 1).setFill()
        NSRect(x: 318 + 48, y: 570, width: 320, height: 180).fill()    // another page element
    }
}

final class Controller: NSObject, NSWindowDelegate {
    let window: NSWindow
    let page: PageView
    var savedFrame = NSRect.zero
    var startVideoRect = NSRect.zero  // video rect in screen coordinates before a transition
    var log: FileHandle?

    init(window: NSWindow, page: PageView) {
        self.window = window; self.page = page
        super.init()
        window.delegate = self
    }

    func screenRect(_ r: NSRect) -> NSRect { window.convertToScreen(page.convert(r, to: nil)) }

    /// The frame AppKit gives a fullscreen window: the whole screen minus a camera housing, if any.
    func fullscreenFrame(_ screen: NSScreen) -> NSRect {
        var f = screen.frame
        f.size.height -= screen.safeAreaInsets.top
        return f
    }

    /// Video rect in screen coordinates for the windowed layout at `frame`, without laying anything out.
    func windowedVideoRect(in frame: NSRect) -> NSRect {
        let r = page.videoRect(fullscreen: false, in: NSRect(origin: .zero, size: frame.size))
        return NSRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    // MARK: overlay mode
    var overlay: NSWindow?
    var overlayVideo: AVPlayerLayer?
    var overlayBackdrop = CALayer()
    var overlayLink: CADisplayLink?
    var overlayWiggle = false

    func makeOverlay(frame: NSRect) {
        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.ignoresMouseEvents = true
        w.collectionBehavior = overlayKind == "floating" ? [.canJoinAllSpaces, .stationary, .ignoresCycle] : [.fullScreenAuxiliary, .canJoinAllSpaces]
        if overlayKind == "floating" { w.level = NSWindow.Level(rawValue: overlayLevel) }
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size)); v.wantsLayer = true
        w.contentView = v
        overlayBackdrop = CALayer(); overlayBackdrop.backgroundColor = NSColor.black.cgColor
        overlayBackdrop.frame = v.bounds; overlayBackdrop.opacity = 0
        let video = AVPlayerLayer(player: page.player); video.videoGravity = .resizeAspect
        video.anchorPoint = .zero
        v.layer?.addSublayer(overlayBackdrop); v.layer?.addSublayer(video)
        if overlayKind == "floating" { w.orderFrontRegardless() } else { window.addChildWindow(w, ordered: .above) }
        overlay = w; overlayVideo = video
        if nudge != "none" {
            overlayLink = w.screen?.displayLink(target: self, selector: #selector(nudgeOverlay(_:)))
            overlayLink?.add(to: .main, forMode: .common)
        }
    }
    @objc func nudgeOverlay(_ l: CADisplayLink) {
        guard let w = overlay else { l.invalidate(); return }
        var f = w.frame; overlayWiggle.toggle(); f.size.height += overlayWiggle ? 1 : -1
        w.setFrame(f, display: false)
    }
    /// Overlay coordinates are the overlay window's (bottom-left origin, like screen coordinates).
    func overlayRect(_ screenRect: NSRect) -> NSRect { guard let o = overlay else { return .zero }
        return NSRect(x: screenRect.minX - o.frame.minX, y: screenRect.minY - o.frame.minY, width: screenRect.width, height: screenRect.height) }
    func animateOverlay(from: NSRect, to: NSRect, backdrop: (Float, Float), duration: Double) {
        guard let video = overlayVideo else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        video.frame = overlayRect(to)
        let a = animation("frame", from: NSValue(rect: overlayRect(from)), to: NSValue(rect: overlayRect(to)), duration: duration)
        // Animate bounds + position (frame is not animatable); express both from the rects.
        let fb = overlayRect(from), tb = overlayRect(to)
        let b = animation("bounds", from: NSValue(rect: NSRect(origin: .zero, size: fb.size)), to: NSValue(rect: NSRect(origin: .zero, size: tb.size)), duration: duration)
        let p = animation("position", from: NSValue(point: fb.origin), to: NSValue(point: tb.origin), duration: duration)
        _ = a
        video.add(b, forKey: "b"); video.add(p, forKey: "p")
        overlayBackdrop.opacity = backdrop.1
        overlayBackdrop.add(animation("opacity", from: backdrop.0, to: backdrop.1, duration: duration), forKey: "o")
        CATransaction.commit()
    }
    func removeOverlay() {
        overlayLink?.invalidate(); overlayLink = nil
        if let o = overlay { if o.parent != nil { window.removeChildWindow(o) }; o.orderOut(nil) }
        overlay = nil; overlayVideo = nil
    }

    func toggle() {
        Tracer.shared.arm("toggle")
        if mode == "overlay" {
            if !window.styleMask.contains(.fullScreen) {
                savedFrame = window.frame
                startVideoRect = screenRect(page.videoHost.frame)
            } else {
                startVideoRect = screenRect(page.videoHost.frame)
            }
            window.toggleFullScreen(nil)
            return
        }
        guard mode == "pre" else { window.toggleFullScreen(nil); return }
        if !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main {
            savedFrame = window.frame
            startVideoRect = screenRect(page.videoHost.frame)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if !keepOpaque {
                window.isOpaque = false
                window.backgroundColor = .clear
                page.layer?.backgroundColor = NSColor.clear.cgColor
            }
            page.fullscreenLayout = true
            window.setFrame(fullscreenFrame(screen), display: false)
            page.layoutSubtreeIfNeeded()
            page.needsDisplay = true
            prepared = (startVideoRect, screenRect(page.videoHost.frame))
            animateVideo(from: prepared!.0, to: prepared!.1, duration: 1, entering: true, speed: 0)
            CATransaction.commit()
        }
        window.toggleFullScreen(nil)
    }
    var prepared: (NSRect, NSRect)?

    func restoreWindowed() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        page.videoHost.layer?.removeAnimation(forKey: "fluid")
        page.backdrop.removeAnimation(forKey: "fluid")
        page.fullscreenLayout = false
        page.backdrop.opacity = 0
        window.setFrame(savedFrame, display: true)
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        page.layer?.backgroundColor = NSColor(calibratedRed: 0.957, green: 0.957, blue: 0.949, alpha: 1).cgColor
        page.layoutSubtreeIfNeeded()
        page.needsDisplay = true
        CATransaction.commit()
    }

    // Only answer the custom-animation callbacks when a custom mode is on, so `default` is AppKit's path.
    override func responds(to sel: Selector!) -> Bool {
        let custom: [Selector] = [#selector(customWindowsToEnterFullScreen(for:)), #selector(customWindowsToExitFullScreen(for:)),
                                  #selector(window(_:startCustomAnimationToEnterFullScreenOn:withDuration:)),
                                  #selector(window(_:startCustomAnimationToExitFullScreenWithDuration:))]
        if custom.contains(sel) { return mode != "default" }
        return super.responds(to: sel)
    }

    func windowWillEnterFullScreen(_ n: Notification) {
        if mode == "pre" || mode == "overlay" { return }
        savedFrame = window.frame
        startVideoRect = screenRect(page.videoHost.frame)
        if mode == "default" { page.fullscreenLayout = true; page.needsLayout = true; page.needsDisplay = true }
    }
    func windowDidEnterFullScreen(_ n: Notification) {
        if mode == "overlay" { page.fullscreenLayout = true; page.backdrop.opacity = 1; page.needsLayout = true; window.alphaValue = 1; removeOverlay(); return }
        page.fullscreenLayout = true; page.needsLayout = true; page.backdrop.opacity = 1
        if mode == "pre" { window.isOpaque = true; prepared = nil }
    }
    func windowWillExitFullScreen(_ n: Notification) {
        if mode == "pre" || mode == "overlay" { return }
        startVideoRect = screenRect(page.videoHost.frame)
        if mode == "default" { page.fullscreenLayout = false; page.needsLayout = true; page.needsDisplay = true; page.backdrop.opacity = 0 }
    }
    func windowDidExitFullScreen(_ n: Notification) {
        if mode == "overlay" { window.alphaValue = 1; removeOverlay(); return }
        if mode == "pre" { restoreWindowed(); return }
        page.fullscreenLayout = false; page.needsLayout = true; page.needsDisplay = true; page.backdrop.opacity = 0 }

    func customWindowsToEnterFullScreen(for window: NSWindow) -> [NSWindow]? {
        if mode == "overlay", overlayKind == "listed", let screen = window.screen {
            makeOverlay(frame: fullscreenFrame(screen)); return [window, overlay!]
        }
        return [window]
    }
    func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? {
        if mode == "overlay", overlayKind == "listed" { makeOverlay(frame: window.frame); return [window, overlay!] }
        return [window]
    }

    func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenOn screen: NSScreen, withDuration d: TimeInterval) {
        let duration = fixedDuration > 0 ? fixedDuration : d
        Tracer.shared.write("startCustomEnter d=\(d)")
        if mode == "overlay" {
            let final = fullscreenFrame(screen)
            if overlay == nil { makeOverlay(frame: final) }
            window.alphaValue = 0
            CATransaction.begin(); CATransaction.setDisableActions(true)
            page.fullscreenLayout = true
            window.setFrame(final, display: true)
            page.layoutSubtreeIfNeeded()
            CATransaction.commit()
            animateOverlay(from: startVideoRect, to: screenRect(page.videoHost.frame), backdrop: (0, 1), duration: duration)
            return
        }
        if mode == "pre", let (from, to) = prepared {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            animateVideo(from: from, to: to, duration: duration, entering: true)
            CATransaction.commit()
            return
        }
        if mode == "frame" {
            page.fullscreenLayout = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration; ctx.timingFunction = timing()
                window.animator().setFrame(screen.frame, display: true)
            }
            return
        }
        // transform / zoomclip: final geometry first, then the inverse transform animates to identity.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        page.fullscreenLayout = true
        window.setFrame(screen.frame, display: false)
        page.layoutSubtreeIfNeeded()
        page.needsDisplay = true
        animateVideo(from: startVideoRect, to: screenRect(page.videoHost.frame), duration: duration, entering: true)
        CATransaction.commit()
    }

    func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration d: TimeInterval) {
        let duration = fixedDuration > 0 ? fixedDuration : d
        if mode == "overlay" {
            if overlay == nil { makeOverlay(frame: window.frame) }
            window.alphaValue = 0
            let target = windowedVideoRect(in: savedFrame)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            page.fullscreenLayout = false
            page.backdrop.opacity = 0
            window.setFrame(savedFrame, display: true)
            page.layoutSubtreeIfNeeded(); page.needsDisplay = true
            CATransaction.commit()
            animateOverlay(from: startVideoRect, to: target, backdrop: (1, 0), duration: duration)
            return
        }
        if mode == "pre" {
            // Stay fullscreen-sized; move the video to where the windowed layout will put it, fade the backdrop.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            window.isOpaque = false
            window.backgroundColor = .clear
            page.layer?.backgroundColor = NSColor.clear.cgColor
            animateVideo(from: windowedVideoRect(in: savedFrame), to: screenRect(page.videoHost.frame), duration: duration, entering: false)
            CATransaction.commit()
            return
        }
        if mode == "frame" {
            page.fullscreenLayout = false
            page.backdrop.opacity = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration; ctx.timingFunction = timing()
                window.animator().setFrame(savedFrame, display: true)
            }
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        page.fullscreenLayout = false
        window.setFrame(savedFrame, display: false)
        window.styleMask.remove(.fullScreen)
        page.layoutSubtreeIfNeeded()
        page.needsDisplay = true
        animateVideo(from: startVideoRect, to: screenRect(page.videoHost.frame), duration: duration, entering: false)
        CATransaction.commit()
    }

    /// The video layer is already at `to`; give it a transform that puts it at `from` and animate that away.
    func animateVideo(from: NSRect, to: NSRect, duration: Double, entering: Bool, speed: Float = 1) {
        guard let layer = page.videoHost.layer, to.width > 0, to.height > 0 else { return }
        let sx = from.width / to.width, sy = from.height / to.height
        // Screen coordinates grow upwards, the page is flipped: convert the centre offset accordingly.
        let dx = from.midX - to.midX, dy = -(from.midY - to.midY)
        // Layer-backed view layers anchor at (0,0); express the transform around the layer's centre.
        let b = layer.bounds
        var t = CATransform3DMakeTranslation(b.midX, b.midY, 0)
        t = CATransform3DTranslate(t, dx, dy, 0)
        t = CATransform3DScale(t, sx, sy, 1)
        t = CATransform3DTranslate(t, -b.midX, -b.midY, 0)
        // Entering: the layer sits at `to` and starts transformed onto `from`. Exiting (pre mode): the layer sits at
        // its fullscreen rect `to` and ends transformed onto the windowed rect `from`, held there until the swap.
        let a = mode == "pre" && !entering
            ? animation("transform", from: NSValue(caTransform3D: CATransform3DIdentity), to: NSValue(caTransform3D: t), duration: duration)
            : animation("transform", from: NSValue(caTransform3D: t), to: NSValue(caTransform3D: CATransform3DIdentity), duration: duration)
        let fade = animation("opacity", from: entering ? 0 : 1, to: entering ? 1 : 0, duration: duration)
        for x in [a, fade] { x.speed = speed; x.isRemovedOnCompletion = mode != "pre"; x.fillMode = .both }
        layer.add(a, forKey: "fluid")
        page.backdrop.opacity = entering ? 1 : 0
        page.backdrop.add(fade, forKey: "fluid")
        if mode == "zoomclip" {
            // Clip to the source rect's aspect ratio at the start (here equal), matching WebKit's mask animation.
            let mask = CALayer(); mask.backgroundColor = NSColor.black.cgColor; mask.frame = b
            layer.mask = mask
            CATransaction.setCompletionBlock { layer.mask = nil }
        }
    }
}

/// Per-display-frame log of what Core Animation is presenting, to tell "not animating" from "not composited".
final class Tracer: NSObject {
    static let shared = Tracer()
    var page: PageView?
    var window: NSWindow?
    var link: CADisplayLink?
    var until = 0.0
    var wiggle = false
    let out = FileHandle(forWritingAtPath: { let p = NSHomeDirectory() + "/Library/Logs/FluidFullscreen/refapp.log"
        FileManager.default.createFile(atPath: p, contents: nil); return p }())
    func arm(_ why: String) {
        write("ARM \(why) mode=\(mode)")
        until = CACurrentMediaTime() + 1.5
        if link == nil, let screen = NSScreen.main {
            link = screen.displayLink(target: self, selector: #selector(tick(_:)))
            link?.add(to: .main, forMode: .common)
        }
    }
    func write(_ s: String) { out?.write(String(format: "%.6f %@\n", CACurrentMediaTime(), s).data(using: .utf8)!) }
    @objc func tick(_ l: CADisplayLink) {
        if CACurrentMediaTime() > until { l.invalidate(); link = nil; return }
        guard let page, let window else { return }
        if !window.styleMask.contains(.fullScreen) || CACurrentMediaTime() < until - 0.9 {
            switch nudge {
            case "display": page.needsDisplay = true; window.displayIfNeeded()
            case "frame":
                var f = window.frame; wiggle.toggle(); f.size.height += wiggle ? 1 : -1
                window.setFrame(f, display: true)
            case "flush": page.videoHost.layer?.setNeedsDisplay(); CATransaction.flush()
            case "same": window.setFrame(window.frame, display: true)
            case "move":  // half a point = one backing pixel on Retina; origin only, so no layout
                var o = window.frame.origin; wiggle.toggle(); o.x += wiggle ? 0.5 : -0.5
                window.setFrameOrigin(o)
            case "alpha": wiggle.toggle(); window.alphaValue = wiggle ? 0.999 : 1
            case "shadow": window.invalidateShadow()
            default: break
            }
        }
        let v = page.videoHost.layer?.presentation()
        write(String(format: "tick win=%@ fs=%d m11=%.3f tx=%.1f ty=%.1f backdrop=%.2f anims=%@", NSStringFromRect(window.frame),
                     window.styleMask.contains(.fullScreen) ? 1 : 0, v?.transform.m11 ?? -1, v?.transform.m41 ?? 0, v?.transform.m42 ?? 0,
                     page.backdrop.presentation()?.opacity ?? -1, (page.videoHost.layer?.animationKeys() ?? []).description))
    }
}

final class App: NSObject, NSApplicationDelegate {
    var controller: Controller!
    var monitor: Any?
    func applicationDidFinishLaunching(_ n: Notification) {
        let player = AVPlayer(url: URL(fileURLWithPath: clipPath))
        player.actionAtItemEnd = .none
        player.isMuted = true   // never play sound: it takes the user's AirPods from their other devices
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { _ in player.seek(to: .zero) }
        let page = PageView(player: player)
        let window = NSWindow(contentRect: NSRect(x: 160, y: 140, width: 1400, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.title = "FluidRef \(mode)"
        window.contentView = page
        window.collectionBehavior = .fullScreenPrimary
        controller = Controller(window: window, page: page)
        Tracer.shared.page = page; Tracer.shared.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            switch e.charactersIgnoringModifiers {
            case "f": self.controller.toggle()
            case "p": player.play()
            case "k": player.pause()
            case "q": NSApp.terminate(nil)
            default: if e.keyCode == 53, window.styleMask.contains(.fullScreen) { self.controller.toggle() } else { return e }
            }
            return nil
        }
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
