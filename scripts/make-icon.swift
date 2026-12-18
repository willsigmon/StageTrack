import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Render the viewfinder mark at each native size. No asset downloads and no
// reliance on SF Symbols in app artwork.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func ink(_ hex: Int) -> CGColor {
    CGColor(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255, alpha: 1)
}

func render(_ pixels: Int, name: String) {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    let tile = CGPath(roundedRect: CGRect(x: 96, y: 96, width: 832, height: 832), cornerWidth: 192,
                      cornerHeight: 192, transform: nil)
    context.addPath(tile)
    context.clip()
    let ramp = CGGradient(colorsSpace: rgb, colors: [ink(0x3D4855), ink(0x09121D)] as CFArray, locations: nil)!
    context.drawLinearGradient(ramp, start: CGPoint(x: 512, y: 928), end: CGPoint(x: 512, y: 96), options: [])
    context.translateBy(x: 512, y: 512)
    func disk(_ radius: Double, _ hex: Int) {
        context.setFillColor(ink(hex))
        context.fillEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
    }
    disk(228, 0x071018)
    disk(202, 0x426367)
    disk(187, 0x123338)
    disk(153, 0x091A24)
    disk(101, 0xFFAC62)
    context.setStrokeColor(ink(0xF2F4F7))
    context.setLineWidth(pixels <= 32 ? 66 : 50)
    context.setLineCap(.round)
    for _ in 0..<4 {
        context.move(to: CGPoint(x: 119, y: 275))
        context.addLine(to: CGPoint(x: 196, y: 275))
        context.addArc(tangent1End: CGPoint(x: 275, y: 275), tangent2End: CGPoint(x: 275, y: 196), radius: 79)
        context.addLine(to: CGPoint(x: 275, y: 119))
        context.strokePath()
        context.rotate(by: .pi / 2)
    }
    let url = directory.appendingPathComponent(name)
    let sink = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(sink, context.makeImage()!, nil)
    if !CGImageDestinationFinalize(sink) { exit(1) }
}

for size in [16, 32, 128, 256, 512] {
    render(size, name: "icon_\(size)x\(size).png")
    render(size * 2, name: "icon_\(size)x\(size)@2x.png")
}
