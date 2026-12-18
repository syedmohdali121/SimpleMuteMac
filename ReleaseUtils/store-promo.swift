#!/usr/bin/env swift
// Draws the Chrome Web Store's small promo tile: the logo, the name and one line, on the
// store screenshots' dark backdrop. 24-bit RGB, as the store refuses alpha.
//
//   swift ReleaseUtils/store-promo.swift <logo.png> <destination.png>

import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("\(message)\n".data(using: .utf8)!)
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: store-promo.swift <logo.png> <destination.png>\n".data(using: .utf8)!)
    exit(2)
}
guard let logo = NSImage(contentsOfFile: args[1]) else { fail("cannot read \(args[1]) as an image") }

let (width, height) = (440, 280)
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

func colour(_ hex: Int) -> NSColor {
    NSColor(deviceRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
// The backdrop of store-screenshot.swift, its glow sized for the small tile.
NSGradient(starting: colour(0x161b22), ending: colour(0x0d1117))!.draw(in: canvas, angle: -90)
NSGradient(colors: [colour(0x4c8dff).withAlphaComponent(0.22), colour(0x4c8dff).withAlphaComponent(0)])!
    .draw(fromCenter: NSPoint(x: canvas.midX, y: canvas.maxY), radius: 0,
          toCenter: NSPoint(x: canvas.midX, y: canvas.maxY), radius: 300,
          options: [])

logo.draw(in: NSRect(x: (width - 120) / 2, y: 118, width: 120, height: 120))

func line(_ text: String, size: CGFloat, weight: NSFont.Weight, colour: NSColor, y: CGFloat) {
    let centred = NSMutableParagraphStyle()
    centred.alignment = .center
    NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                  .foregroundColor: colour, .paragraphStyle: centred])
        .draw(in: NSRect(x: 0, y: y, width: CGFloat(width), height: size * 1.4))
}
line("SimpleMuteMac", size: 30, weight: .semibold, colour: .white, y: 62)
line("One shortcut mutes your Mac and your web meeting", size: 14, weight: .regular, colour: colour(0xc9d1d9), y: 34)

NSGraphicsContext.restoreGraphicsState()
guard let drawn = rep.cgImage,
      let opaque = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
    fail("cannot flatten the canvas")
}
opaque.draw(drawn, in: CGRect(x: 0, y: 0, width: width, height: height))
guard let flat = opaque.makeImage(),
      let png = NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:]) else { fail("cannot encode PNG") }
do { try png.write(to: URL(fileURLWithPath: args[2])) } catch { fail("cannot write \(args[2]): \(error)") }
