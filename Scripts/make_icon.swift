import AppKit
import Foundation

let outPath = CommandLine.arguments.dropFirst().first ?? "AppIcon.png"
let size: CGFloat = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
    fatalError("Failed to create graphics context")
}
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// Squircle background with deep HUD gradient
let bgRect = CGRect(x: 48, y: 48, width: size - 96, height: size - 96)
let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 210, yRadius: 210)
let bgGrad = NSGradient(colors: [
    NSColor(calibratedRed: 0.04, green: 0.08, blue: 0.16, alpha: 1.0),
    NSColor(calibratedRed: 0.07, green: 0.14, blue: 0.27, alpha: 1.0),
])!
bgGrad.draw(in: bgPath, angle: -45)

// Outer subtle cyan border
NSColor(calibratedRed: 0.0, green: 0.90, blue: 0.98, alpha: 0.35).setStroke()
bgPath.lineWidth = 10
bgPath.stroke()

// Center HUD progress ring
let center = CGPoint(x: size / 2, y: size / 2)
let radius: CGFloat = 290

let trackPath = NSBezierPath()
trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
NSColor(calibratedRed: 1, green: 1, blue: 1, alpha: 0.12).setStroke()
trackPath.lineWidth = 54
trackPath.stroke()

let arcPath = NSBezierPath()
arcPath.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 300, clockwise: true)
arcPath.lineCapStyle = .round
NSColor(calibratedRed: 0.05, green: 0.88, blue: 0.96, alpha: 1.0).setStroke()
arcPath.lineWidth = 54
arcPath.stroke()

// Inner pulse waveform
let wave = NSBezierPath()
wave.move(to: CGPoint(x: center.x - 165, y: center.y))
wave.line(to: CGPoint(x: center.x - 85, y: center.y))
wave.line(to: CGPoint(x: center.x - 35, y: center.y + 110))
wave.line(to: CGPoint(x: center.x + 28, y: center.y - 120))
wave.line(to: CGPoint(x: center.x + 82, y: center.y + 52))
wave.line(to: CGPoint(x: center.x + 120, y: center.y))
wave.line(to: CGPoint(x: center.x + 165, y: center.y))
wave.lineCapStyle = .round
wave.lineJoinStyle = .round
NSColor(calibratedRed: 0.25, green: 0.95, blue: 0.65, alpha: 1.0).setStroke()
wave.lineWidth = 34
wave.stroke()

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode PNG")
}
try pngData.write(to: URL(fileURLWithPath: outPath))
