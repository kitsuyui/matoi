// SPDX-License-Identifier: GPL-3.0-only
import AppKit

enum IconError: Error, LocalizedError {
    case missingOutputDirectory
    case outputIsNotDirectory(String)
    case failedToWrite(String)

    var errorDescription: String? {
        switch self {
        case .missingOutputDirectory:
            return "Usage: Icon.swift OUTPUT.iconset"
        case .outputIsNotDirectory(let path):
            return "Output path is not a directory: \(path)"
        case .failedToWrite(let path):
            return "Could not write \(path)"
        }
    }
}

let side: CGFloat = 1024

func png(size: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let scale = CGFloat(size) / side
    context.cgContext.scaleBy(x: scale, y: scale)

    let canvas = NSRect(x: 0, y: 0, width: side, height: side)
    let body = NSBezierPath(roundedRect: canvas.insetBy(dx: 44, dy: 44), xRadius: 230, yRadius: 230)

    NSColor(calibratedRed: 0.015, green: 0.08, blue: 0.18, alpha: 1).setFill()
    body.fill()

    let field = NSGradient(colors: [
        NSColor(calibratedRed: 0.02, green: 0.74, blue: 0.72, alpha: 1),
        NSColor(calibratedRed: 0.02, green: 0.35, blue: 0.56, alpha: 1),
        NSColor(calibratedRed: 0.02, green: 0.13, blue: 0.30, alpha: 1)
    ])!
    field.draw(in: body, angle: 52)

    let glow = NSBezierPath(ovalIn: NSRect(x: 210, y: 420, width: 600, height: 520))
    NSGraphicsContext.current?.saveGraphicsState()
    body.addClip()
    NSGradient(starting: NSColor(calibratedWhite: 1, alpha: 0.18), ending: .clear)!
        .draw(in: glow, angle: 90)
    NSGraphicsContext.current?.restoreGraphicsState()

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 512, y: 800))
    arrow.line(to: NSPoint(x: 735, y: 568))
    arrow.line(to: NSPoint(x: 630, y: 568))
    arrow.line(to: NSPoint(x: 630, y: 388))
    arrow.line(to: NSPoint(x: 394, y: 388))
    arrow.line(to: NSPoint(x: 394, y: 568))
    arrow.line(to: NSPoint(x: 289, y: 568))
    arrow.close()

    let shadow = NSShadow()
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.30)
    shadow.shadowBlurRadius = 26
    shadow.shadowOffset = NSSize(width: 0, height: -20)
    shadow.set()
    NSColor.white.setFill()
    arrow.fill()

    NSGraphicsContext.current?.saveGraphicsState()
    NSColor(calibratedRed: 0.44, green: 1.0, blue: 0.89, alpha: 1).setStroke()
    let check = NSBezierPath()
    check.move(to: NSPoint(x: 385, y: 259))
    check.line(to: NSPoint(x: 477, y: 175))
    check.line(to: NSPoint(x: 661, y: 362))
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    check.lineWidth = 68
    check.stroke()
    NSGraphicsContext.current?.restoreGraphicsState()

    return bitmap.representation(using: .png, properties: [:])
}

let names = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

do {
    guard CommandLine.arguments.count == 2 else { throw IconError.missingOutputDirectory }
    let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw IconError.outputIsNotDirectory(destination.path)
    }
    for (pixels, name) in names {
        let target = destination.appendingPathComponent(name)
        guard let data = png(size: pixels) else { throw IconError.failedToWrite(target.path) }
        try data.write(to: target, options: .atomic)
    }
} catch {
    fputs("Icon generator: \(error.localizedDescription)\n", stderr)
    exit(1)
}
