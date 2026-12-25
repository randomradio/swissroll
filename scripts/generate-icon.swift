import AppKit
import CoreGraphics
import Foundation

let destination = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon.icns")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Swissroll-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
    CGColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
}

func render(size: Int) throws -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(data: nil, width: size, height: size,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "SwissrollIcon", code: 1)
    }
    context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    let tile = CGPath(roundedRect: CGRect(x: 48, y: 48, width: 928, height: 928),
                      cornerWidth: 215, cornerHeight: 215, transform: nil)
    context.addPath(tile)
    context.clip()
    let gradient = CGGradient(colorsSpace: space,
                              colors: [color(225, 112, 65), color(171, 62, 39)] as CFArray,
                              locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 140, y: 920),
                               end: CGPoint(x: 850, y: 80), options: [])

    let disc = CGRect(x: 183, y: 183, width: 658, height: 658)
    context.setShadow(offset: CGSize(width: 0, height: -22), blur: 28,
                      color: color(99, 40, 27).copy(alpha: 0.35))
    context.setFillColor(color(255, 241, 212))
    context.fillEllipse(in: disc)
    context.setShadow(offset: .zero, blur: 0)
    context.setStrokeColor(color(117, 49, 32))
    context.setLineWidth(18)
    context.strokeEllipse(in: disc.insetBy(dx: 9, dy: 9))

    let spiral = CGMutablePath()
    let turns = CGFloat.pi * 4.5
    let steps = 240
    for step in 0...steps {
        let fraction = CGFloat(step) / CGFloat(steps)
        let angle = -.pi / 2 + fraction * turns
        let radius = 273 - fraction * 249
        let point = CGPoint(x: 512 + radius * cos(angle), y: 512 + radius * sin(angle))
        if step == 0 { spiral.move(to: point) } else { spiral.addLine(to: point) }
    }
    context.addPath(spiral)
    context.setStrokeColor(color(184, 77, 45))
    context.setLineWidth(62)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()

    guard let image = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw NSError(domain: "SwissrollIcon", code: 2)
    }
    return png
}

for points in [16, 32, 128, 256, 512] {
    try render(size: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(size: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", destination.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else { throw NSError(domain: "SwissrollIcon", code: 3) }
