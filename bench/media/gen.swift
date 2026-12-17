// Renders the benchmark test pattern as raw BGRA frames on stdout.
// usage: swift gen.swift <width> <height> <fps> <seconds> | ffmpeg -f rawvideo -pix_fmt bgra -s WxH -r FPS -i - ...
//
// Layout (all sizes relative to the short side so every aspect ratio decodes the same way):
//   - magenta (#FF00FF) border band: the analyser finds the video rectangle from it
//   - 16-cell barcode strip under the top border: frame number, MSB first, white = 1
//   - large frame counter + timestamp text, a sweeping bar and a rotating hand for visible motion
//   - checkerboards in the corners: high-contrast edges for geometry checks
import CoreGraphics
import CoreText
import Foundation

let args = CommandLine.arguments
let W = Int(args[1])!, H = Int(args[2])!, fps = Int(args[3])!, seconds = Double(args[4])!
let frames = Int(Double(fps) * seconds)
let s = CGFloat(min(W, H)) / 1080
let border = 32 * s
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
// Flip so y grows downwards like the screen.
ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, 1])! }

func text(_ str: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat) {
    let font = CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
    let attr = NSAttributedString(string: str, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(1, 1, 1)])
    let line = CTLineCreateWithAttributedString(attr)
    ctx.saveGState()
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func checker(_ x: CGFloat, _ y: CGFloat, _ n: Int, _ cell: CGFloat) {
    for i in 0..<n { for j in 0..<n {
        ctx.setFillColor((i + j) % 2 == 0 ? rgb(1, 1, 1) : rgb(0, 0, 0))
        ctx.fill(CGRect(x: x + CGFloat(i) * cell, y: y + CGFloat(j) * cell, width: cell, height: cell))
    } }
}

let out = FileHandle.standardOutput
for f in 0..<frames {
    let t = Double(f) / Double(fps)
    ctx.setFillColor(rgb(0.06, 0.08, 0.16)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    // Border.
    ctx.setFillColor(rgb(1, 0, 1))
    ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(W), height: border))
    ctx.fill(CGRect(x: 0, y: CGFloat(H) - border, width: CGFloat(W), height: border))
    ctx.fill(CGRect(x: 0, y: 0, width: border, height: CGFloat(H)))
    ctx.fill(CGRect(x: CGFloat(W) - border, y: 0, width: border, height: CGFloat(H)))
    // Barcode.
    let bx = border * 2, bw = CGFloat(W) - border * 4, by = border * 1.5, bh = 48 * s
    for bit in 0..<16 {
        let on = (f >> (15 - bit)) & 1 == 1
        ctx.setFillColor(on ? rgb(1, 1, 1) : rgb(0, 0, 0))
        ctx.fill(CGRect(x: bx + bw * CGFloat(bit) / 16, y: by, width: bw / 16, height: bh))
    }
    // Sweeping bar: one pass per second.
    let phase = CGFloat(t.truncatingRemainder(dividingBy: 1))
    ctx.setFillColor(rgb(0.2, 0.9, 1))
    ctx.fill(CGRect(x: border + phase * (CGFloat(W) - 2 * border - 24 * s), y: by + bh + 16 * s,
                    width: 24 * s, height: CGFloat(H) - 2 * border - bh - by))
    // Rotating hand: one turn per two seconds.
    let cx = CGFloat(W) / 2, cy = CGFloat(H) * 0.62, r = 220 * s, a = CGFloat(t) * .pi
    ctx.setStrokeColor(rgb(1, 0.8, 0.1)); ctx.setLineWidth(18 * s)
    ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    ctx.move(to: CGPoint(x: cx, y: cy)); ctx.addLine(to: CGPoint(x: cx + r * sin(a), y: cy - r * cos(a))); ctx.strokePath()
    // Corner checkerboards.
    let cell = 16 * s, inset = border + 16 * s, n = 6
    checker(inset, CGFloat(H) - inset - CGFloat(n) * cell, n, cell)
    checker(CGFloat(W) - inset - CGFloat(n) * cell, CGFloat(H) - inset - CGFloat(n) * cell, n, cell)
    // Labels.
    text(String(format: "F %06d", f), 120 * s, border * 2, by + bh + 150 * s)
    text(String(format: "t %02d:%06.3f  %d fps  %dx%d", Int(t) / 60, t.truncatingRemainder(dividingBy: 60), fps, W, H),
         48 * s, border * 2, by + bh + 220 * s)
    out.write(Data(bytes: ctx.data!, count: W * H * 4))
}
