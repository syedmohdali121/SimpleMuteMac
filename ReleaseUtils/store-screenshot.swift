#!/usr/bin/env swift
// Lays a screenshot onto a store-sized canvas (Partner Center and the Chrome Web Store want
// 1280×800 or 640×400): scaled to fit inside a margin, never enlarged, centred on a dark
// backdrop in the site's colours, keeping the screenshot's own transparent window shadow.
//
//   swift ReleaseUtils/store-screenshot.swift <source.png> <destination.png> [width height]

import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("\(message)\n".data(using: .utf8)!)
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 3 || args.count == 5 else {
    FileHandle.standardError.write("usage: store-screenshot.swift <source.png> <destination.png> [width height]\n".data(using: .utf8)!)
    exit(2)
}
let width = args.count == 5 ? Int(args[3]) ?? 0 : 1280
let height = args.count == 5 ? Int(args[4]) ?? 0 : 800
guard width > 0, height > 0 else { fail("width and height must be positive") }
guard let source = NSImage(contentsOf: URL(fileURLWithPath: args[1])),
      let shot = source.representations.first as? NSBitmapImageRep ?? NSBitmapImageRep(data: source.tiffRepresentation ?? Data()) else {
    fail("cannot read \(args[1]) as an image")
}

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep) else {
    fail("cannot make a \(width)×\(height) canvas")
}
rep.size = NSSize(width: width, height: height) // one point per pixel
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high

let canvas = NSRect(x: 0, y: 0, width: width, height: height)
func colour(_ hex: Int) -> NSColor {
    NSColor(deviceRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}
// The site's dark background, lifted towards the top by a glow of its accent blue.
NSGradient(starting: colour(0x161b22), ending: colour(0x0d1117))!.draw(in: canvas, angle: -90)
NSGradient(colors: [colour(0x4c8dff).withAlphaComponent(0.22), colour(0x4c8dff).withAlphaComponent(0)])!
    .draw(fromCenter: NSPoint(x: canvas.midX, y: canvas.maxY), radius: 0,
          toCenter: NSPoint(x: canvas.midX, y: canvas.maxY), radius: CGFloat(max(width, height)) * 0.6,
          options: [])

let margin = CGFloat(min(width, height)) * 0.06
let pixels = NSSize(width: shot.pixelsWide, height: shot.pixelsHigh)
let scale = min(1, (CGFloat(width) - 2 * margin) / pixels.width, (CGFloat(height) - 2 * margin) / pixels.height)
let size = NSSize(width: (pixels.width * scale).rounded(), height: (pixels.height * scale).rounded())
let frame = NSRect(x: ((CGFloat(width) - size.width) / 2).rounded(), y: ((CGFloat(height) - size.height) / 2).rounded(),
                   width: size.width, height: size.height)
shot.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)

NSGraphicsContext.restoreGraphicsState()
// The backdrop covers the whole canvas, so the alpha channel carries nothing; the Chrome
// Web Store refuses screenshots that have one. Written as 24-bit RGB.
guard let drawn = rep.cgImage,
      let opaque = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
    fail("cannot flatten the canvas")
}
opaque.draw(drawn, in: CGRect(x: 0, y: 0, width: width, height: height))
guard let flat = opaque.makeImage(),
      let png = NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:]) else { fail("cannot encode PNG") }
do { try png.write(to: URL(fileURLWithPath: args[2])) } catch { fail("cannot write \(args[2]): \(error)") }
