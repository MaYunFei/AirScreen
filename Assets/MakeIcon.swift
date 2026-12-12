import AppKit
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 1024
    let transform = AffineTransform(scale: scale); (transform as NSAffineTransform).concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 196, yRadius: 196)
    NSGradient(starting: NSColor(calibratedRed: 0.09, green: 0.66, blue: 0.96, alpha: 1), ending: NSColor(calibratedRed: 0.12, green: 0.23, blue: 0.78, alpha: 1))!.draw(in: tile, angle: -70)
    let screen = NSBezierPath(roundedRect: NSRect(x: 224, y: 350, width: 576, height: 368), xRadius: 38, yRadius: 38)
    NSColor.white.setStroke(); screen.lineWidth = 28; screen.stroke()
    // A triangular wireless receiver sits beneath the display.
    let receiver = NSBezierPath(); receiver.move(to: NSPoint(x: 512, y: 468)); receiver.line(to: NSPoint(x: 348, y: 250)); receiver.line(to: NSPoint(x: 676, y: 250)); receiver.close()
    NSColor(calibratedRed: 0.13, green: 0.43, blue: 0.86, alpha: 1).setStroke(); receiver.lineWidth = 42; receiver.lineJoinStyle = .round; receiver.stroke()
    NSColor.white.setFill(); receiver.fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}
for size in [16,32,128,256,512] {
    try draw(size).write(to: output.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size*2).write(to: output.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
