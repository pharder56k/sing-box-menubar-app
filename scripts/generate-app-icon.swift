#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO

/// Zero-dependency generator for SingBoxMenuBar's native macOS AppIcon.icns.
/// Approved Concept 4: Twin Wing S (瑞士双翼) on a dark graphite macOS squircle plate.
/// Reference geometry: 128x128 SVG coordinate space scaled cleanly to 16..1024px.

struct IconSpec {
    let filename: String
    let pixelSize: Int
}

let iconSpecs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", pixelSize: 16),
    IconSpec(filename: "icon_16x16@2x.png", pixelSize: 32),
    IconSpec(filename: "icon_32x32.png", pixelSize: 32),
    IconSpec(filename: "icon_32x32@2x.png", pixelSize: 64),
    IconSpec(filename: "icon_128x128.png", pixelSize: 128),
    IconSpec(filename: "icon_128x128@2x.png", pixelSize: 256),
    IconSpec(filename: "icon_256x256.png", pixelSize: 256),
    IconSpec(filename: "icon_256x256@2x.png", pixelSize: 512),
    IconSpec(filename: "icon_512x512.png", pixelSize: 512),
    IconSpec(filename: "icon_512x512@2x.png", pixelSize: 1024),
]

/// Converts 128x128 top-left SVG coordinates into bottom-left CoreGraphics coordinates.
func svgPoint(_ x: CGFloat, _ y: CGFloat, scale: CGFloat) -> CGPoint {
    CGPoint(x: x * scale, y: (128.0 - y) * scale)
}

func makeRoundedPolygonPath(points: [CGPoint], cornerRadius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    guard points.count >= 3 else { return path }

    let last = points[points.count - 1]
    let first = points[0]
    let startMid = CGPoint(x: (last.x + first.x) * 0.5, y: (last.y + first.y) * 0.5)
    path.move(to: startMid)

    for i in 0..<points.count {
        let current = points[i]
        let next = points[(i + 1) % points.count]
        path.addArc(tangent1End: current, tangent2End: next, radius: cornerRadius)
    }
    path.closeSubpath()
    return path
}

func renderIconImage(pixelSize: Int) -> CGImage? {
    let size = CGFloat(pixelSize)
    let s = size / 128.0
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 1. macOS Squircle background plate (SVG rect x=4 y=4 w=120 h=120 rx=28)
    let plateRect = CGRect(x: 4.0 * s, y: 4.0 * s, width: 120.0 * s, height: 120.0 * s)
    let cornerRadius = 28.0 * s
    let platePath = CGPath(roundedRect: plateRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(platePath)
    ctx.clip()

    // Diagonal dark graphite linear gradient: #22252C (top-left) -> #111317 (bottom-right)
    let bgColors = [
        CGColor(red: 0x22 / 255.0, green: 0x25 / 255.0, blue: 0x2C / 255.0, alpha: 1.0),
        CGColor(red: 0x11 / 255.0, green: 0x13 / 255.0, blue: 0x17 / 255.0, alpha: 1.0),
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: svgPoint(4.0, 4.0, scale: s),
            end: svgPoint(124.0, 124.0, scale: s),
            options: []
        )
    }

    // Subtle inner rim border: inset 1px, stroke #FFFFFF @ 14% opacity, lineWidth 1.5
    let borderInset = 1.0 * s
    let borderRect = plateRect.insetBy(dx: borderInset, dy: borderInset)
    let borderRadius = max(1.0, cornerRadius - borderInset)
    let borderPath = CGPath(roundedRect: borderRect, cornerWidth: borderRadius, cornerHeight: borderRadius, transform: nil)
    ctx.addPath(borderPath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    ctx.setLineWidth(max(0.75, 1.5 * s))
    ctx.strokePath()

    let wingCornerRadius = 3.2 * s

    // 2. Upper White Wing: (40, 34) -> (96, 34) -> (86.5, 58) -> (29, 58), gradient #FFFFFF -> #CBD5E1
    let upperWingPoints = [
        svgPoint(40.0, 34.0, scale: s),
        svgPoint(96.0, 34.0, scale: s),
        svgPoint(86.5, 58.0, scale: s),
        svgPoint(29.0, 58.0, scale: s),
    ]
    let upperWingPath = makeRoundedPolygonPath(points: upperWingPoints, cornerRadius: wingCornerRadius)

    ctx.saveGState()
    if pixelSize >= 64 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.4 * s),
            blur: 3.2 * s,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.34)
        )
    }
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addPath(upperWingPath)
    ctx.clip()

    let whiteWingColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        CGColor(red: 0xCB / 255.0, green: 0xD5 / 255.0, blue: 0xE1 / 255.0, alpha: 1.0),
    ] as CFArray
    if let whiteGradient = CGGradient(colorsSpace: colorSpace, colors: whiteWingColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            whiteGradient,
            start: svgPoint(62.5, 34.0, scale: s),
            end: svgPoint(62.5, 58.0, scale: s),
            options: []
        )
    }
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // 3. Lower Emerald Wing: (43, 70) -> (99, 70) -> (89.5, 94) -> (32, 94), gradient #34D399 -> #059669
    let lowerWingPoints = [
        svgPoint(43.0, 70.0, scale: s),
        svgPoint(99.0, 70.0, scale: s),
        svgPoint(89.5, 94.0, scale: s),
        svgPoint(32.0, 94.0, scale: s),
    ]
    let lowerWingPath = makeRoundedPolygonPath(points: lowerWingPoints, cornerRadius: wingCornerRadius)

    ctx.saveGState()
    if pixelSize >= 64 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.6 * s),
            blur: 4.5 * s,
            color: CGColor(red: 0x05 / 255.0, green: 0x96 / 255.0, blue: 0x69 / 255.0, alpha: 0.38)
        )
    }
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addPath(lowerWingPath)
    ctx.clip()

    let emeraldWingColors = [
        CGColor(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1.0),
        CGColor(red: 0x05 / 255.0, green: 0x96 / 255.0, blue: 0x69 / 255.0, alpha: 1.0),
    ] as CFArray
    if let emeraldGradient = CGGradient(colorsSpace: colorSpace, colors: emeraldWingColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            emeraldGradient,
            start: svgPoint(65.5, 70.0, scale: s),
            end: svgPoint(65.5, 94.0, scale: s),
            options: []
        )
    }
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    ctx.restoreGState()
    return ctx.makeImage()
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw NSError(domain: "AppIconGenerator", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create PNG image destination at \(url.path)"
        ])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "AppIconGenerator", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Failed to write PNG image to \(url.path)"
        ])
    }
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-app-icon.swift <output-icns-path>\n", stderr)
    exit(2)
}

let outputICNSURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let fileManager = FileManager.default
let tempDir = fileManager.temporaryDirectory.appendingPathComponent("singbox-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

defer {
    try? fileManager.removeItem(at: tempDir)
}

do {
    try fileManager.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: outputICNSURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    for spec in iconSpecs {
        guard let image = renderIconImage(pixelSize: spec.pixelSize) else {
            throw NSError(domain: "AppIconGenerator", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Failed to render \(spec.filename) (\(spec.pixelSize)px)"
            ])
        }
        try writePNG(image, to: iconsetDir.appendingPathComponent(spec.filename))
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNSURL.path]
    let stderrPipe = Pipe()
    process.standardError = stderrPipe
    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        fputs("ERROR: iconutil failed (\(process.terminationStatus)): \(errText)\n", stderr)
        exit(1)
    }
} catch {
    fputs("ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
