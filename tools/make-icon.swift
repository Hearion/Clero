import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let image = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { _ in
    func transition(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius).fill()
    }

    let shape = NSBezierPath(roundedRect: NSRect(x: 44, y: 44, width: 424, height: 424), xRadius: 104, yRadius: 104)
    let clay = NSColor(srgbRed: 0.66, green: 0.25, blue: 0.13, alpha: 1)
    let peach = NSColor(srgbRed: 0.94, green: 0.58, blue: 0.31, alpha: 1)
    NSGradient(starting: clay, ending: peach)?.draw(in: shape, angle: 78)
    let cream = NSColor(srgbRed: 1, green: 0.94, blue: 0.85, alpha: 1)
    let ink = NSColor(srgbRed: 0.22, green: 0.12, blue: 0.10, alpha: 1)
    transition(ink.withAlphaComponent(0.30), 122, 123, 219, 250, 27)
    transition(cream, 114, 137, 219, 250, 27)
    transition(ink.withAlphaComponent(0.20), 154, 319, 120, 15, 7)
    transition(ink.withAlphaComponent(0.20), 154, 276, 86, 15, 7)
    transition(ink.withAlphaComponent(0.20), 154, 233, 62, 15, 7)
    transition(ink, 248, 117, 151, 151, 44)
    let check = NSBezierPath()
    check.move(to: NSPoint(x: 285, y: 190))
    check.line(to: NSPoint(x: 313, y: 162))
    check.line(to: NSPoint(x: 365, y: 222))
    check.lineWidth = 15
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    cream.setStroke()
    check.stroke()
    return true
}
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try rep.representation(using: .png, properties: [:])!.write(to: output)
