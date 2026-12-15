import AppKit
import Foundation

// A paper glider in motion. The system applies its own Mac app icon mask.
let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let scales = [16, 32, 128, 256, 512]
for points in scales {
    for scale in [1, 2] {
        let pixels = points * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let factor = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: factor, y: factor)
        let tile = NSBezierPath(roundedRect: NSRect(x: 88, y: 88, width: 848, height: 848), xRadius: 191, yRadius: 191)
        let high = NSColor(srgbRed: 0.47, green: 0.42, blue: 1, alpha: 1)
        let low = NSColor(srgbRed: 0.16, green: 0.13, blue: 0.62, alpha: 1)
        NSGradient(starting: high, ending: low)?.draw(in: tile, angle: -62)
        NSColor.white.withAlphaComponent(0.13).setStroke()
        tile.lineWidth = 8
        tile.stroke()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 204, y: 315))
        path.curve(to: NSPoint(x: 434, y: 392), controlPoint1: NSPoint(x: 340, y: 188), controlPoint2: NSPoint(x: 322, y: 418))
        path.lineWidth = 34
        path.lineCapStyle = .round
        NSColor(srgbRed: 0.41, green: 0.89, blue: 0.99, alpha: 1).setStroke()
        path.stroke()
        func facet(_ points: [CGPoint], _ color: NSColor) {
            let plane = NSBezierPath()
            for (index, point) in points.enumerated() {
                if index == 0 { plane.move(to: point) } else { plane.line(to: point) }
            }
            plane.close()
            plane.lineJoinStyle = .round
            plane.lineWidth = 18
            color.set()
            plane.fill()
            plane.stroke()
        }
        let nose = CGPoint(x: 782,y: 756)
        facet([nose, CGPoint(x: 447,y: 292),CGPoint(x: 421,y: 455)], NSColor(srgbRed: 0.49,green: 0.76,blue: 1,alpha: 1))
        facet([nose,CGPoint(x: 434,y: 451),CGPoint(x: 218,y: 536)], .white)
        facet([nose,CGPoint(x: 499,y: 419),CGPoint(x: 681,y: 276)], NSColor(srgbRed: 0.9,green: 0.96,blue: 1,alpha: 1))
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        try png.write(to: folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
