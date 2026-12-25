#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO

/// Zero-dependency generator for SingBoxMenuBar's native macOS AppIcon.icns.
/// Direction B · Precision Instrument aesthetic: dark graphite squircle plate
/// with subtle emerald ambient glow and crisp white/emerald geometric hexagon emblem.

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

func makeHexagonPath(center: CGPoint, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    for i in 0..<6 {
        // Point-top precision hexagon (matches StatusBarIconRenderer)
        let angle = (CGFloat(i) * 60.0 + 90.0) * .pi / 180.0
        let pt = CGPoint(
            x: center.x + radius * cos(angle),
            y: center.y + radius * sin(angle)
        )
        if i == 0 {
            path.move(to: pt)
        } else {
            path.addLine(to: pt)
        }
    }
    path.closeSubpath()
    return path
}

func makeRoundedRectPath(rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
}

func renderIconImage(pixelSize: Int) -> CGImage? {
    let size = CGFloat(pixelSize)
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

    // Apple macOS icon grid proportions (~80.5% plate inset inside canvas)
    let inset = size * 0.0975
    let plateRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = plateRect.width * 0.225
    let platePath = makeRoundedRectPath(rect: plateRect, cornerRadius: cornerRadius)

    // 1. Subtle ground drop shadow on larger sizes
    ctx.saveGState()
    if pixelSize >= 64 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.018),
            blur: size * 0.036,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
        )
    }
    ctx.addPath(platePath)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.095, blue: 0.12, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Dark graphite plate gradient fill + subtle emerald ambient core glow
    ctx.saveGState()
    ctx.addPath(platePath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.145, green: 0.165, blue: 0.200, alpha: 1.0), // #252A33 top
        CGColor(red: 0.078, green: 0.090, blue: 0.114, alpha: 1.0), // #14171D bottom
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: plateRect.midX, y: plateRect.maxY),
            end: CGPoint(x: plateRect.midX, y: plateRect.minY),
            options: []
        )
    }

    let center = CGPoint(x: size * 0.5, y: size * 0.5)

    // Subtle radial emerald instrument glow behind the hexagon
    let glowColors = [
        CGColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 0.22), // #10B981
        CGColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 0.06),
        CGColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 0.0),
    ] as CFArray
    if let glowGradient = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawRadialGradient(
            glowGradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: plateRect.width * 0.55,
            options: []
        )
    }

    // Subtle top specular highlight band inside the plate
    let sheenColors = [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.075),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
    ] as CFArray
    if let sheenGradient = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            sheenGradient,
            start: CGPoint(x: plateRect.midX, y: plateRect.maxY),
            end: CGPoint(x: plateRect.midX, y: plateRect.midY),
            options: []
        )
    }

    // Crisp inner hairline rim stroke (separates dark plate cleanly against dark wallpapers)
    let rimInset = max(0.5, size * 0.004)
    let rimRect = plateRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = makeRoundedRectPath(rect: rimRect, cornerRadius: max(1.0, cornerRadius - rimInset))
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(max(0.75, size * 0.008))
    ctx.strokePath()

    // 3. Precision geometric guide hexagon (visible on >= 64px icons)
    if pixelSize >= 64 {
        let guideHex = makeHexagonPath(center: center, radius: size * 0.338)
        ctx.addPath(guideHex)
        ctx.setStrokeColor(CGColor(red: 0.204, green: 0.827, blue: 0.600, alpha: 0.24))
        ctx.setLineWidth(max(1.0, size * 0.0065))
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    // 4. Outer precision white hexagon ring (even-odd cutout matching StatusBarIconRenderer)
    let outerRadius = size * 0.285
    let innerCutoutRadius = size * 0.175
    let ringPath = CGMutablePath()
    ringPath.addPath(makeHexagonPath(center: center, radius: outerRadius))
    ringPath.addPath(makeHexagonPath(center: center, radius: innerCutoutRadius))

    ctx.saveGState()
    if pixelSize >= 64 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.009),
            blur: size * 0.022,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.38)
        )
    }
    ctx.addPath(ringPath)
    ctx.clip(using: .evenOdd)

    let ringColors = [
        CGColor(red: 0.992, green: 0.996, blue: 1.0, alpha: 1.0),   // crisp white top
        CGColor(red: 0.845, green: 0.882, blue: 0.925, alpha: 1.0), // cool precision silver bottom
    ] as CFArray
    if let ringGradient = CGGradient(colorsSpace: colorSpace, colors: ringColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            ringGradient,
            start: CGPoint(x: center.x, y: center.y + outerRadius),
            end: CGPoint(x: center.x, y: center.y - outerRadius),
            options: []
        )
    }
    ctx.restoreGState()

    // 5. Center emerald geometric core hexagon
    let coreRadius = size * 0.118
    let corePath = makeHexagonPath(center: center, radius: coreRadius)

    ctx.saveGState()
    if pixelSize >= 64 {
        ctx.setShadow(
            offset: .zero,
            blur: size * 0.028,
            color: CGColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 0.55)
        )
    }
    ctx.addPath(corePath)
    ctx.clip()

    let coreColors = [
        CGColor(red: 0.255, green: 0.902, blue: 0.659, alpha: 1.0), // luminous mint-emerald top
        CGColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), // #10B981 mid
        CGColor(red: 0.024, green: 0.553, blue: 0.396, alpha: 1.0), // #068D65 deep emerald bottom
    ] as CFArray
    if let coreGradient = CGGradient(colorsSpace: colorSpace, colors: coreColors, locations: [0.0, 0.5, 1.0]) {
        ctx.drawLinearGradient(
            coreGradient,
            start: CGPoint(x: center.x, y: center.y + coreRadius),
            end: CGPoint(x: center.x, y: center.y - coreRadius),
            options: []
        )
    }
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
