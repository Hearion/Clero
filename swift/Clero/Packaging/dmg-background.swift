// Renders the disk image window background at 1x and 2x.
// Usage: swift dmg-background.swift <output.tiff>
// The layout matches dmg-settings.py: a 640 × 420 window, Clero at (176, 212), Applications at (464, 212).
import AppKit

let width: CGFloat = 640, height: CGFloat = 420
let ink = NSColor(srgbRed: 0x18 / 255.0, green: 0x27 / 255.0, blue: 0x49 / 255.0, alpha: 1)
let secondary = NSColor(srgbRed: 0x41 / 255.0, green: 0x55 / 255.0, blue: 0x7C / 255.0, alpha: 1)
let tertiary = NSColor(srgbRed: 0x52 / 255.0, green: 0x65 / 255.0, blue: 0x89 / 255.0, alpha: 1)
let accent = NSColor(srgbRed: 0x33 / 255.0, green: 0x5A / 255.0, blue: 0xCE / 255.0, alpha: 1)

func render(scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    // A flipped context so the drawing reads top-down like the Finder coordinates in dmg-settings.py.
    let bitmap = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    bitmap.translateBy(x: 0, y: height)
    bitmap.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)

    // A quiet wash in Clero's chrome colours.
    let wash = NSGradient(colors: [NSColor(srgbRed: 0.976, green: 0.982, blue: 0.996, alpha: 1),
                                   NSColor(srgbRed: 0.918, green: 0.941, blue: 0.984, alpha: 1)])!
    wash.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

    // Two soft wells where the icons sit, so the drop target reads as a place.
    for x in [176.0, 464.0] {
        let well = NSBezierPath(roundedRect: NSRect(x: x - 72, y: 212 - 72, width: 144, height: 144), xRadius: 32, yRadius: 32)
        NSColor.white.withAlphaComponent(0.55).setFill()
        well.fill()
    }

    // The arrow is drawn the way the Clero mark is: one monoline stroke with square ends and a bent corner.
    let arrow = NSBezierPath()
    arrow.lineWidth = 6
    arrow.lineCapStyle = .butt
    arrow.lineJoinStyle = .miter
    arrow.move(to: NSPoint(x: 274, y: 212))
    arrow.line(to: NSPoint(x: 360, y: 212))
    accent.setStroke()
    arrow.stroke()
    let head = NSBezierPath()
    head.lineWidth = 6
    head.lineCapStyle = .butt
    head.lineJoinStyle = .miter
    head.move(to: NSPoint(x: 342, y: 192))
    head.line(to: NSPoint(x: 364, y: 212))
    head.line(to: NSPoint(x: 342, y: 232))
    head.stroke()

    func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, y: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style,
        ]
        NSAttributedString(string: string, attributes: attributes)
            .draw(in: NSRect(x: 0, y: y, width: width, height: size * 1.6))
    }
    text("把 Clero 拖到“应用程序”", size: 21, weight: .semibold, color: ink, y: 40)
    text("放进去就装好了，之后从启动台或“应用程序”打开。", size: 12.5, weight: .regular, color: secondary, y: 74)
    text("首次打开如被拦截：系统设置 › 隐私与安全性 › 仍要打开", size: 11, weight: .regular, color: tertiary, y: 344)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dmg-background.tiff")
// One TIFF with both resolutions, so Finder picks the sharp one on Retina displays.
let image = NSImage(size: NSSize(width: width, height: height))
image.addRepresentation(render(scale: 1))
image.addRepresentation(render(scale: 2))
try! image.tiffRepresentation(using: .lzw, factor: 0)!.write(to: output)
