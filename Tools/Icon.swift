import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = base * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    let shape = NSBezierPath(
      roundedRect: NSRect(x: 103, y: 103, width: 818, height: 818), xRadius: 184, yRadius: 184)
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -18)
    shadow.shadowBlurRadius = 32
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.21)
    shadow.set()
    NSColor.systemBlue.setFill()
    shape.fill()
    NSShadow().set()
    NSGradient(colors: [
      NSColor(srgbRed: 0.18, green: 0.86, blue: 0.82, alpha: 1),
      NSColor(srgbRed: 0.08, green: 0.48, blue: 0.96, alpha: 1),
      NSColor(srgbRed: 0.22, green: 0.19, blue: 0.78, alpha: 1),
    ])!.draw(in: shape, angle: -65)
    let bar = NSBezierPath(
      roundedRect: NSRect(x: 223, y: 510, width: 578, height: 201), xRadius: 61, yRadius: 61)
    NSColor.white.setFill()
    bar.fill()
    NSColor(srgbRed: 0.1, green: 0.47, blue: 0.89, alpha: 1).setFill()
    for x in [315, 420, 525] {
      NSBezierPath(ovalIn: NSRect(x: x, y: 574, width: 73, height: 73)).fill()
    }
    NSBezierPath(
      roundedRect: NSRect(x: 668, y: 557, width: 40, height: 107), xRadius: 20, yRadius: 20
    ).fill()
    let chevron = NSBezierPath()
    chevron.move(to: .init(x: 399, y: 411))
    chevron.line(to: .init(x: 512, y: 319))
    chevron.line(to: .init(x: 625, y: 411))
    chevron.lineWidth = 71
    chevron.lineCapStyle = .round
    chevron.lineJoinStyle = .round
    NSColor.white.setStroke()
    chevron.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let label = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(label))
  }
}
