// Renders the trash assistant's icon: the Clero tile with a trash badge in the lower-right corner,
// so it reads as part of Clero in System Settings and Finder.
// Usage: swift assistant-icon.swift <AppIcon.png> <AssistantIcon.png>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 3, let base = NSImage(contentsOfFile: arguments[1]) else {
    FileHandle.standardError.write("usage: swift assistant-icon.swift <AppIcon.png> <AssistantIcon.png>\n".data(using: .utf8)!)
    exit(1)
}

let side = 1024
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                              bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = NSSize(width: side, height: side)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current?.imageInterpolation = .high

base.draw(in: NSRect(x: 0, y: 0, width: side, height: side))

// The badge overlaps the tile's lower-right corner (AppKit coordinates start at the bottom).
let center = NSPoint(x: 770, y: 254)
let radius: CGFloat = 168
let ring = NSBezierPath(ovalIn: NSRect(x: center.x - radius - 20, y: center.y - radius - 20,
                                       width: (radius + 20) * 2, height: (radius + 20) * 2))
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 24
NSGraphicsContext.saveGraphicsState()
shadow.set()
NSColor.white.setFill()
ring.fill()
NSGraphicsContext.restoreGraphicsState()

let disc = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
NSGradient(starting: NSColor(srgbRed: 0.27, green: 0.45, blue: 0.93, alpha: 1),
           ending: NSColor(srgbRed: 0.18, green: 0.32, blue: 0.78, alpha: 1))!.draw(in: disc, angle: -90)

let configuration = NSImage.SymbolConfiguration(pointSize: 170, weight: .semibold)
    .applying(.init(paletteColors: [.white]))
if let trash = NSImage(systemSymbolName: "trash.fill", accessibilityDescription: nil)?
    .withSymbolConfiguration(configuration) {
    let size = trash.size
    trash.draw(in: NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                          width: size.width, height: size.height))
}

NSGraphicsContext.restoreGraphicsState()
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
print("Wrote \(arguments[2])")
