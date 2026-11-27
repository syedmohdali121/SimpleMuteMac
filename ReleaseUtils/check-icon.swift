#!/usr/bin/env swift
// Fails if an icon has a light rim. Each scan line is followed in from one edge of the image
// to the shape's first solid pixel (alpha above 128); the line is light if that pixel, or any
// visible semi-transparent pixel before it (alpha above 32), has an average brightness above
// 140/255. A dark tile should have no light lines; a leftover background or drop shadow
// shows up as a run of them (#7), even when it is only partly opaque.
//
//   swift ReleaseUtils/check-icon.swift <icon.png>...

import AppKit

let lightBrightness = 140
let solidAlpha = 128
let visibleAlpha = 32       // fainter pixels before the edge are too faint to show as a rim
let allowedShare = 0.02     // per edge, before the edge counts as having a rim

let paths = CommandLine.arguments.dropFirst()
guard !paths.isEmpty else {
    FileHandle.standardError.write("usage: check-icon.swift <icon.png>...\n".data(using: .utf8)!)
    exit(2)
}

var failed = false
print("icon                                     size   bottom      left        right       top")

for path in paths {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        print("\(path): cannot read"); failed = true; continue
    }
    let w = image.width, h = image.height
    // Owned storage, so the pixels outlive the context's draw call.
    let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
    pixels.initialize(repeating: 0, count: w * h * 4)
    defer { pixels.deallocate() }
    guard let ctx = CGContext(data: pixels, width: w, height: h, bitsPerComponent: 8,
                              bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        print("\(path): cannot create context"); failed = true; continue
    }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

    func alpha(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * w + x) * 4 + 3]) }
    func isLight(_ x: Int, _ y: Int) -> Bool {
        let i = (y * w + x) * 4
        let alpha = Int(pixels[i + 3])
        let sum = Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])
        return sum * 255 / (3 * alpha) > lightBrightness   // un-premultiplied
    }

    // (light, measured) over the scan lines that reach a solid pixel, seen from one side.
    func edge(lines: Int, depth: Int, at: (Int, Int) -> (Int, Int)) -> (Int, Int) {
        var light = 0, measured = 0
        for line in 0..<lines {
            var lineIsLight = false
            for step in 0..<depth {
                let (x, y) = at(line, step)
                let a = alpha(x, y)
                if a > visibleAlpha && isLight(x, y) { lineIsLight = true }
                if a > solidAlpha {
                    measured += 1
                    if lineIsLight { light += 1 }
                    break
                }
            }
        }
        return (light, measured)
    }

    let edges = [
        edge(lines: w, depth: h) { ($0, h - 1 - $1) },   // bottom (memory row 0 is the top)
        edge(lines: h, depth: w) { ($1, $0) },           // left
        edge(lines: h, depth: w) { (w - 1 - $1, $0) },   // right
        edge(lines: w, depth: h) { ($0, $1) },           // top
    ]
    var cells: [String] = []
    for (light, measured) in edges {
        let rim = measured == 0 || Double(light) > Double(measured) * allowedShare
        if rim { failed = true }
        cells.append("\(light)/\(measured)\(rim ? "!" : "")".padding(toLength: 12, withPad: " ", startingAt: 0))
    }
    let name = URL(fileURLWithPath: path).lastPathComponent.padding(toLength: 40, withPad: " ", startingAt: 0)
    print("\(name) \("\(w)".padding(toLength: 6, withPad: " ", startingAt: 0)) \(cells.joined())")
}

if failed {
    FileHandle.standardError.write("light rim found (cells marked !): light edge pixels / edge pixels\n".data(using: .utf8)!)
    exit(1)
}
