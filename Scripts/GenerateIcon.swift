#!/usr/bin/env swift
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let input = root.appendingPathComponent("Design/Spacebar.svg")
let assets = root.appendingPathComponent("iblank/Resources/Assets.xcassets")
let icons = assets.appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
guard let source = NSImage(contentsOf: input) else { fatalError("无法加载空格键矢量图") }

var images = [[String: String]]()
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = scale * points
        let file = "Spacebar-\(points)@\(scale)x.png"
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero,
                    operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("导出图标失败") }
        try png.write(to: icons.appendingPathComponent(file))
        images.append(["filename": file, "idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x"])
    }
}
let info: [String: Any] = ["version": 1, "author": "xcode"]
for (dir, json) in [(assets, ["info": info]), (icons, ["images": images, "info": info] as [String: Any])] {
    try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        .write(to: dir.appendingPathComponent("Contents.json"))
}
