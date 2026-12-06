#!/usr/bin/env swift
// Renders the FinderDroid app icon (1024×1024 PNG) and fills App/Assets.xcassets/AppIcon.appiconset.
// Usage (from macos/):  swift scripts/render-icon.swift
import AppKit

let size: CGFloat = 1024

func renderIcon() -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS icon grid: 824×824 rounded square centred in 1024, with a soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    ctx.saveGState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    NSColor.black.setFill()
    tilePath.fill()
    ctx.restoreGState()

    ctx.saveGState()
    tilePath.addClip()
    NSGradient(colors: [
        NSColor(srgbRed: 0.20, green: 0.84, blue: 0.53, alpha: 1),  // green
        NSColor(srgbRed: 0.05, green: 0.60, blue: 0.86, alpha: 1),  // teal-blue
        NSColor(srgbRed: 0.18, green: 0.33, blue: 0.93, alpha: 1),  // blue
    ])!.draw(in: tile, angle: -60)

    // Subtle top highlight.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    ctx.restoreGState()

    // Phone body.
    let phone = CGRect(x: 512 - 190, y: 512 - 300, width: 380, height: 600)
    let phonePath = NSBezierPath(roundedRect: phone, xRadius: 72, yRadius: 72)
    ctx.saveGState()
    let phoneShadow = NSShadow()
    phoneShadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    phoneShadow.shadowBlurRadius = 30
    phoneShadow.shadowOffset = NSSize(width: 0, height: -14)
    phoneShadow.set()
    NSColor.white.setFill()
    phonePath.fill()
    ctx.restoreGState()

    // Screen.
    let screen = phone.insetBy(dx: 24, dy: 24)
    let screenPath = NSBezierPath(roundedRect: screen, xRadius: 52, yRadius: 52)
    ctx.saveGState()
    screenPath.addClip()
    NSGradient(colors: [
        NSColor(srgbRed: 0.93, green: 0.97, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 0.84, green: 0.92, blue: 0.99, alpha: 1),
    ])!.draw(in: screen, angle: -90)
    ctx.restoreGState()

    // Camera dot.
    NSColor(srgbRed: 0.12, green: 0.15, blue: 0.22, alpha: 1).setFill()
    NSBezierPath(ovalIn: CGRect(x: 512 - 13, y: screen.maxY - 50, width: 26, height: 26)).fill()

    // Folder glyph on the screen.
    let config = NSImage.SymbolConfiguration(pointSize: 230, weight: .regular)
        .applying(.init(paletteColors: [NSColor(srgbRed: 0.10, green: 0.52, blue: 0.95, alpha: 1)]))
    if let folder = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let s = folder.size
        folder.draw(in: CGRect(x: 512 - s.width / 2, y: 470 - s.height / 2, width: s.width, height: s.height))
    }

    // Sync arrows badge in the bottom-right corner of the phone.
    let badge = CGRect(x: phone.maxX - 120, y: phone.minY - 40, width: 200, height: 200)
    ctx.saveGState()
    let badgeShadow = NSShadow()
    badgeShadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    badgeShadow.shadowBlurRadius = 18
    badgeShadow.shadowOffset = NSSize(width: 0, height: -8)
    badgeShadow.set()
    NSColor(srgbRed: 0.20, green: 0.84, blue: 0.53, alpha: 1).setFill()
    NSBezierPath(ovalIn: badge).fill()
    ctx.restoreGState()
    NSColor.white.setStroke()
    let ring = NSBezierPath(ovalIn: badge.insetBy(dx: 5, dy: 5))
    ring.lineWidth = 10
    ring.stroke()
    let arrowsConfig = NSImage.SymbolConfiguration(pointSize: 100, weight: .bold)
        .applying(.init(paletteColors: [.white]))
    if let arrows = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(arrowsConfig) {
        let s = arrows.size
        arrows.draw(in: CGRect(x: badge.midX - s.width / 2, y: badge.midY - s.height / 2, width: s.width, height: s.height))
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func resized(_ rep: NSBitmapImageRep, to pixels: Int) -> Data {
    let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
    NSGraphicsContext.current!.imageInterpolation = .high
    rep.draw(in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return out.representation(using: .png, properties: [:])!
}

let iconSet = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
let master = renderIcon()

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try resized(master, to: pixels).write(to: iconSet.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: iconSet.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": ["author": "xcode", "version": 1]], options: .prettyPrinted)
    .write(to: iconSet.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Icon written to \(iconSet.path)")

// MARK: - Volume icon: a phone seen from the front, used for the mounted phone in Finder.

func renderPhone() -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let body = CGRect(x: 512 - 235, y: 40, width: 470, height: 944)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 92, yRadius: 92)
    ctx.saveGState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    NSColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 1).setFill()
    bodyPath.fill()
    ctx.restoreGState()

    // Metallic rim.
    let rim = NSBezierPath(roundedRect: body.insetBy(dx: 3, dy: 3), xRadius: 89, yRadius: 89)
    rim.lineWidth = 6
    NSGradient(colors: [NSColor(white: 0.62, alpha: 1), NSColor(white: 0.30, alpha: 1)])!
        .draw(in: rim, angle: -90)
    NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1).setFill()
    NSBezierPath(roundedRect: body.insetBy(dx: 9, dy: 9), xRadius: 84, yRadius: 84).fill()

    // Screen with a soft wallpaper.
    let screen = body.insetBy(dx: 26, dy: 26)
    let screenPath = NSBezierPath(roundedRect: screen, xRadius: 70, yRadius: 70)
    ctx.saveGState()
    screenPath.addClip()
    NSGradient(colors: [
        NSColor(srgbRed: 0.20, green: 0.84, blue: 0.62, alpha: 1),
        NSColor(srgbRed: 0.10, green: 0.55, blue: 0.90, alpha: 1),
        NSColor(srgbRed: 0.25, green: 0.25, blue: 0.80, alpha: 1),
    ])!.draw(in: screen, angle: -70)
    NSColor.white.withAlphaComponent(0.12).setFill()
    NSBezierPath(ovalIn: CGRect(x: screen.minX - 160, y: screen.midY - 40, width: 560, height: 560)).fill()
    ctx.restoreGState()

    // Punch-hole camera.
    NSColor.black.setFill()
    NSBezierPath(ovalIn: CGRect(x: 512 - 17, y: screen.maxY - 58, width: 34, height: 34)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let phone = renderPhone()
let volumeIconSet = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("VolumeIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: volumeIconSet)
try FileManager.default.createDirectory(at: volumeIconSet, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try resized(phone, to: points).write(to: volumeIconSet.appendingPathComponent("icon_\(points)x\(points).png"))
    try resized(phone, to: points * 2).write(to: volumeIconSet.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let resources = URL(fileURLWithPath: "FileSystem/Resources", isDirectory: true)
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", volumeIconSet.path, "-o", resources.appendingPathComponent("VolumeIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try resized(phone, to: 512).write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("VolumeIcon-preview.png"))
print("Volume icon written to \(resources.path)/VolumeIcon.icns")

// The same phone picture is shown in the app's device window.
let phoneSet = URL(fileURLWithPath: "App/Assets.xcassets/PhoneImage.imageset", isDirectory: true)
try FileManager.default.createDirectory(at: phoneSet, withIntermediateDirectories: true)
try resized(phone, to: 256).write(to: phoneSet.appendingPathComponent("phone.png"))
try resized(phone, to: 512).write(to: phoneSet.appendingPathComponent("phone@2x.png"))
let phoneContents: [String: Any] = [
    "images": [
        ["idiom": "universal", "scale": "1x", "filename": "phone.png"],
        ["idiom": "universal", "scale": "2x", "filename": "phone@2x.png"],
    ],
    "info": ["author": "xcode", "version": 1],
]
try JSONSerialization.data(withJSONObject: phoneContents, options: [.prettyPrinted, .sortedKeys])
    .write(to: phoneSet.appendingPathComponent("Contents.json"))
print("Phone image written to \(phoneSet.path)")
