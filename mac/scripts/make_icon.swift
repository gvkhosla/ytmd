#!/usr/bin/env swift
// Renders the app icon: an emerald squircle holding a play mark over transcript
// lines. Run through scripts/build_app.sh; no external assets required.

import AppKit
import Foundation

let outputDirectory = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let iconset = URL(fileURLWithPath: outputDirectory).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func emerald(_ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: 0.016, green: 0.471, blue: 0.341, alpha: alpha)
}

func render(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    let inset = size * 0.055
    let tile = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = tile.width * 0.235

    // Apple's icon grid: a squircle with a soft vertical gradient.
    let path = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.043, green: 0.561, blue: 0.412, alpha: 1),
        ending: NSColor(srgbRed: 0.004, green: 0.353, blue: 0.259, alpha: 1)
    )!
    gradient.draw(in: path, angle: -90)

    // Play mark.
    let playWidth = tile.width * 0.20
    let playHeight = tile.width * 0.24
    let centerX = tile.midX - tile.width * 0.115
    let centerY = tile.midY + tile.height * 0.115
    let play = NSBezierPath()
    play.move(to: NSPoint(x: centerX - playWidth / 2, y: centerY + playHeight / 2))
    play.line(to: NSPoint(x: centerX - playWidth / 2, y: centerY - playHeight / 2))
    play.line(to: NSPoint(x: centerX + playWidth / 2, y: centerY))
    play.close()
    NSColor.white.setFill()
    play.fill()

    // Three transcript lines, the last one short, as on a timestamped page.
    let lineHeight = max(1.0, size * 0.032)
    let lineSpacing = lineHeight * 2.05
    let widths: [CGFloat] = [0.56, 0.44, 0.30]
    var y = tile.midY - tile.height * 0.075
    for width in widths {
        let line = NSRect(
            x: tile.minX + tile.width * 0.20,
            y: y,
            width: tile.width * width,
            height: lineHeight
        )
        NSColor.white.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: line, xRadius: lineHeight / 2, yRadius: lineHeight / 2).fill()
        y -= lineSpacing
    }

    return image
}

func png(_ image: NSImage, size: CGFloat, to url: URL) throws {
    let target = NSImage(size: NSSize(width: size, height: size))
    target.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    target.unlockFocus()
    guard let tiff = target.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "could not encode PNG"])
    }
    try data.write(to: url)
}

let master = render(size: 1024)
let variants: [(String, CGFloat)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, size) in variants {
    try png(master, size: size, to: iconset.appendingPathComponent(name))
}
print("wrote \(iconset.path)")
