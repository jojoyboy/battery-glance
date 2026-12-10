import AppKit
import CoreGraphics

let size = 1024
let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                       bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: 1)
}

let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                  cornerWidth: 182, cornerHeight: 182, transform: nil)
canvas.saveGState()
canvas.setShadow(offset: CGSize(width: 0, height: -14), blur: 32,
                 color: CGColor(gray: 0, alpha: 0.3))
canvas.setFillColor(color(0.06, 0.18, 0.21))
canvas.addPath(tile)
canvas.fillPath()
canvas.restoreGState()
canvas.saveGState()
canvas.addPath(tile)
canvas.clip()
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0.12, 0.34, 0.33), color(0.04, 0.12, 0.17)] as CFArray,
                          locations: [0, 1])!
canvas.drawLinearGradient(gradient, start: CGPoint(x: 100, y: 924), end: CGPoint(x: 900, y: 120), options: [])
canvas.restoreGState()

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
canvas.setStrokeColor(color(0.90, 0.99, 0.98))
canvas.setLineWidth(36)
canvas.addPath(rounded(CGRect(x: 233, y: 356, width: 502, height: 312), 72))
canvas.strokePath()
canvas.setFillColor(color(0.90, 0.99, 0.98))
canvas.addPath(rounded(CGRect(x: 768, y: 465, width: 33, height: 94), 16))
canvas.fillPath()
canvas.setFillColor(color(0.41, 0.94, 0.71))
canvas.addPath(rounded(CGRect(x: 283, y: 406, width: 282, height: 212), 38))
canvas.fillPath()

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let image = NSBitmapImageRep(cgImage: canvas.makeImage()!)
try image.representation(using: .png, properties: [:])!.write(to: output)
