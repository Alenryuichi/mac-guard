#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// Converts a square icon artwork into a macOS HIG continuous-curvature squircle AppIcon.icns
/// (and optional 512px squircle PNG preview) using only native CoreGraphics, AppKit, and iconutil.
///
/// Usage:
///   swift scripts/generate-icon.swift <source-image> <output.icns> [optional-preview.png]

guard CommandLine.arguments.count == 3 || CommandLine.arguments.count == 4 else {
    fputs("Usage: swift generate-icon.swift <source-image> <output.icns> [preview.png]\n", stderr)
    exit(2)
}

let sourcePath = CommandLine.arguments[1]
let outputICNSPath = CommandLine.arguments[2]
let previewPNGPath: String? = CommandLine.arguments.count == 4 ? CommandLine.arguments[3] : nil

let outputURL = URL(fileURLWithPath: outputICNSPath)
let fileManager = FileManager.default

guard let sourceNSImage = NSImage(contentsOfFile: sourcePath) else {
    fputs("ERROR: Failed to load icon source image at \(sourcePath)\n", stderr)
    exit(1)
}
var sourceRect = CGRect(origin: .zero, size: sourceNSImage.size)
guard let sourceCGImage = sourceNSImage.cgImage(forProposedRect: &sourceRect, context: nil, hints: nil) else {
    fputs("ERROR: Failed to decode CGImage from \(sourcePath)\n", stderr)
    exit(1)
}

func renderHIGSquircleIcon(from src: CGImage, pixelSize: Int) -> CGImage? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        return nil
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Normalize coordinates to Apple's 1024x1024 macOS icon grid (824x824 inner tile).
    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186
    let tilePath = CGPath(
        roundedRect: tileRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    // 1. Soft studio ambient drop shadow matching native macOS Dock/Finder icon depth.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 32,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.30)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clipped full-bleed artwork inside the continuous squircle tile.
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    ctx.draw(src, in: tileRect)

    // 3. Delicate hairline edge definition so light ceramic tiles stay crisp on Light Mode Finder/Dock.
    let innerRect = tileRect.insetBy(dx: 2.5, dy: 2.5)
    let innerPath = CGPath(
        roundedRect: innerRect,
        cornerWidth: cornerRadius - 2.5,
        cornerHeight: cornerRadius - 2.5,
        transform: nil
    )
    ctx.addPath(innerPath)
    ctx.setLineWidth(4.5)
    ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.07))
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "MacGuardIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

let tempDir = fileManager.temporaryDirectory.appendingPathComponent("macguard-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

do {
    try fileManager.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: tempDir) }

    let specs: [(name: String, pixels: Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]

    for spec in specs {
        guard let img = renderHIGSquircleIcon(from: sourceCGImage, pixelSize: spec.pixels) else {
            fputs("ERROR: Failed to render \(spec.name)\n", stderr)
            exit(1)
        }
        try writePNG(img, to: iconsetDir.appendingPathComponent(spec.name))
    }

    if let previewPNGPath,
       let previewImg = renderHIGSquircleIcon(from: sourceCGImage, pixelSize: 512)
    {
        let previewURL = URL(fileURLWithPath: previewPNGPath)
        try fileManager.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writePNG(previewImg, to: previewURL)
    }

    try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if fileManager.fileExists(atPath: outputURL.path) {
        try fileManager.removeItem(at: outputURL)
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputURL.path]
    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        fputs("ERROR: iconutil exited with status \(process.terminationStatus)\n", stderr)
        exit(1)
    }
} catch {
    fputs("ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
