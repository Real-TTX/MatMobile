// Draws the app icon of MatPhoto (the mark of MatPhoto's docs/logo/matphoto-maskable.svg, full bleed, no alpha) at 1024 px.
// swift scripts/make-icon.swift Apps/MatPhoto/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import AppKit

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
    fatalError("no context")
}

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

// the coordinates of the SVG: 64 × 64, y down
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: CGFloat(size) / 64, y: -CGFloat(size) / 64)
context.setFillColor(color(0xB81F8A))
context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))

// <g transform="translate(9.6 9.6) scale(0.7)">
context.translateBy(x: 9.6, y: 9.6)
context.scaleBy(x: 0.7, y: 0.7)

// the photo behind: rect 17,11 36×28 rx 4, rotate(-9 35 25)
context.saveGState()
context.translateBy(x: 35, y: 25)
context.rotate(by: -9 * .pi / 180)
context.translateBy(x: -35, y: -25)
context.addPath(CGPath(roundedRect: CGRect(x: 17, y: 11, width: 36, height: 28), cornerWidth: 4, cornerHeight: 4, transform: nil))
context.setFillColor(color(0xF6D5EA))
context.fillPath()
context.restoreGState()

// the photo in front: rect 11,20 40×32 rx 4
context.addPath(CGPath(roundedRect: CGRect(x: 11, y: 20, width: 40, height: 32), cornerWidth: 4, cornerHeight: 4, transform: nil))
context.setFillColor(color(0xFFFFFF))
context.fillPath()

// the hills: M15.5 47.5 25 36.5 l6.5 7 4.5-4.5 10.5 8.5z
let hills = CGMutablePath()
hills.move(to: CGPoint(x: 15.5, y: 47.5))
hills.addLine(to: CGPoint(x: 25, y: 36.5))
hills.addLine(to: CGPoint(x: 31.5, y: 43.5))
hills.addLine(to: CGPoint(x: 36, y: 39))
hills.addLine(to: CGPoint(x: 46.5, y: 47.5))
hills.closeSubpath()
context.addPath(hills)
context.setFillColor(color(0xB81F8A))
context.fillPath()

// the sun: circle 40.5,29 r 4
context.setFillColor(color(0x7E1560))
context.fillEllipse(in: CGRect(x: 36.5, y: 25, width: 8, height: 8))

guard let image = context.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
    fatalError("no image")
}

try png.write(to: URL(fileURLWithPath: output))
print("wrote \(output)")
