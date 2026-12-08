#!/usr/bin/env swift
// generate-appicon.swift
// 使用 CoreGraphics / AppKit 矢量渲染 HopClip 原生 macOS 风格应用图标（全套 10 种分辨率 PNG）

import AppKit
import CoreGraphics
import Foundation

struct IconSpec {
    let filename: String
    let sizePt: Int
    let scale: Int
    var pixelSize: Int { sizePt * scale }
}

let specs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", sizePt: 16, scale: 1),
    IconSpec(filename: "icon_16x16@2x.png", sizePt: 16, scale: 2),
    IconSpec(filename: "icon_32x32.png", sizePt: 32, scale: 1),
    IconSpec(filename: "icon_32x32@2x.png", sizePt: 32, scale: 2),
    IconSpec(filename: "icon_128x128.png", sizePt: 128, scale: 1),
    IconSpec(filename: "icon_128x128@2x.png", sizePt: 128, scale: 2),
    IconSpec(filename: "icon_256x256.png", sizePt: 256, scale: 1),
    IconSpec(filename: "icon_256x256@2x.png", sizePt: 256, scale: 2),
    IconSpec(filename: "icon_512x512.png", sizePt: 512, scale: 1),
    IconSpec(filename: "icon_512x512@2x.png", sizePt: 512, scale: 2)
]

func drawHopClipIcon(in ctx: CGContext, size: CGFloat) {
    // 基于 1024×1024 设计坐标系等比缩放
    let s = size / 1024.0
    ctx.saveGState()
    ctx.scaleBy(x: s, y: s)

    // 1. macOS 标准圆角矩形底板（824×824 居中，圆角 186，留出 HIG 标准透明外边距）
    let cardRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // 柔和外阴影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28))
    ctx.setFillColor(CGColor(red: 0.14, green: 0.24, blue: 0.62, alpha: 1.0))
    ctx.addPath(cardPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 底板深靛蓝到电光青渐变
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors: [CGColor] = [
        CGColor(red: 0.12, green: 0.18, blue: 0.48, alpha: 1.0),  // 深靛蓝
        CGColor(red: 0.15, green: 0.39, blue: 0.88, alpha: 1.0),  // 现代亮蓝
        CGColor(red: 0.08, green: 0.68, blue: 0.88, alpha: 1.0)   // 清爽青蓝
    ]
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors as CFArray, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: 160, y: 100),
            end: CGPoint(x: 860, y: 924),
            options: []
        )
    }

    // 顶部微弱高光光晕
    let glowColors: [CGColor] = [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.20),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
    ]
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors as CFArray, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: 512, y: 880),
            startRadius: 0,
            endCenter: CGPoint(x: 512, y: 880),
            endRadius: 520,
            options: []
        )
    }
    ctx.restoreGState()

    // 细微内描边提升通透质感
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.25))
    ctx.setLineWidth(6)
    ctx.strokePath()
    ctx.restoreGState()

    // 2. 背后叠放的历史卡片（象征“无限历史”）
    let backCardRect = CGRect(x: 324, y: 208, width: 416, height: 500)
    let backCardPath = CGPath(roundedRect: backCardRect, cornerWidth: 52, cornerHeight: 52, transform: nil)
    ctx.saveGState()
    ctx.translateBy(x: 532, y: 458)
    ctx.rotate(by: -0.09) // 轻微右倾露出层次感
    ctx.translateBy(x: -532, y: -458)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
    ctx.addPath(backCardPath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
    ctx.setLineWidth(4)
    ctx.addPath(backCardPath)
    ctx.strokePath()
    ctx.restoreGState()

    // 3. 主剪贴板卡片（洁白圆角卡片 + 柔和投影）
    let boardRect = CGRect(x: 274, y: 214, width: 446, height: 536)
    let boardPath = CGPath(roundedRect: boardRect, cornerWidth: 58, cornerHeight: 58, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: CGColor(red: 0.04, green: 0.10, blue: 0.30, alpha: 0.32))
    ctx.setFillColor(CGColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 0.97))
    ctx.addPath(boardPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 4. 剪贴板顶部夹扣（银白磨砂胶囊 + 孔洞）
    let clipRect = CGRect(x: 407, y: 700, width: 180, height: 92)
    let clipPath = CGPath(roundedRect: clipRect, cornerWidth: 34, cornerHeight: 34, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: CGColor(red: 0.05, green: 0.12, blue: 0.32, alpha: 0.24))
    ctx.setFillColor(CGColor(red: 0.94, green: 0.96, blue: 1.0, alpha: 1.0))
    ctx.addPath(clipPath)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()
    let clipColors: [CGColor] = [
        CGColor(red: 0.86, green: 0.91, blue: 0.98, alpha: 1.0),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    ]
    if let clipGrad = CGGradient(colorsSpace: colorSpace, colors: clipColors as CFArray, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(clipGrad, start: CGPoint(x: 497, y: 700), end: CGPoint(x: 497, y: 792), options: [])
    }
    ctx.restoreGState()

    // 夹扣内部小圆孔
    let holeRect = CGRect(x: 477, y: 734, width: 40, height: 24)
    let holePath = CGPath(roundedRect: holeRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
    ctx.setFillColor(CGColor(red: 0.16, green: 0.42, blue: 0.86, alpha: 0.88))
    ctx.addPath(holePath)
    ctx.fillPath()

    // 5. 剪贴板内部文本行（第一行高亮象征命中搜索，下两行柔和蓝灰）
    let line1 = CGPath(roundedRect: CGRect(x: 342, y: 576, width: 292, height: 38), cornerWidth: 19, cornerHeight: 19, transform: nil)
    ctx.setFillColor(CGColor(red: 0.12, green: 0.50, blue: 0.95, alpha: 0.92))
    ctx.addPath(line1)
    ctx.fillPath()

    let line2 = CGPath(roundedRect: CGRect(x: 342, y: 494, width: 310, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil)
    ctx.setFillColor(CGColor(red: 0.62, green: 0.72, blue: 0.86, alpha: 0.75))
    ctx.addPath(line2)
    ctx.fillPath()

    let line3 = CGPath(roundedRect: CGRect(x: 342, y: 416, width: 220, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil)
    ctx.setFillColor(CGColor(red: 0.62, green: 0.72, blue: 0.86, alpha: 0.60))
    ctx.addPath(line3)
    ctx.fillPath()

    let line4 = CGPath(roundedRect: CGRect(x: 342, y: 338, width: 170, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil)
    ctx.setFillColor(CGColor(red: 0.62, green: 0.72, blue: 0.86, alpha: 0.45))
    ctx.addPath(line4)
    ctx.fillPath()

    // 6. 右下角搜索放大镜徽章（象征毫秒级全文搜索）
    let badgeCenter = CGPoint(x: 696, y: 296)
    let badgeRadius: CGFloat = 112
    let badgeRect = CGRect(
        x: badgeCenter.x - badgeRadius,
        y: badgeCenter.y - badgeRadius,
        width: badgeRadius * 2,
        height: badgeRadius * 2
    )

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: CGColor(red: 0.04, green: 0.12, blue: 0.34, alpha: 0.34))
    ctx.setFillColor(CGColor(red: 0.08, green: 0.62, blue: 0.94, alpha: 1.0))
    ctx.fillEllipse(in: badgeRect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: badgeRect)
    ctx.clip()
    let badgeColors: [CGColor] = [
        CGColor(red: 0.05, green: 0.56, blue: 0.94, alpha: 1.0),
        CGColor(red: 0.16, green: 0.78, blue: 0.92, alpha: 1.0)
    ]
    if let badgeGrad = CGGradient(colorsSpace: colorSpace, colors: badgeColors as CFArray, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            badgeGrad,
            start: CGPoint(x: badgeRect.minX, y: badgeRect.minY),
            end: CGPoint(x: badgeRect.maxX, y: badgeRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // 徽章白环描边
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
    ctx.setLineWidth(10)
    ctx.strokeEllipse(in: badgeRect.insetBy(dx: 5, dy: 5))

    // 放大镜图形
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1.0))
    ctx.setLineWidth(20)
    ctx.setLineCap(.round)
    let lensRect = CGRect(x: badgeCenter.x - 48, y: badgeCenter.y - 20, width: 70, height: 70)
    ctx.strokeEllipse(in: lensRect)
    ctx.move(to: CGPoint(x: badgeCenter.x + 12, y: badgeCenter.y - 12))
    ctx.addLine(to: CGPoint(x: badgeCenter.x + 48, y: badgeCenter.y - 48))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()
}

func renderPNG(pixelSize: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to create bitmap rep")
    }

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create NSGraphicsContext")
    }
    NSGraphicsContext.current = nsCtx
    let cgCtx = nsCtx.cgContext
    cgCtx.interpolationQuality = .high
    cgCtx.setAllowsAntialiasing(true)
    cgCtx.setShouldAntialias(true)
    drawHopClipIcon(in: cgCtx, size: CGFloat(pixelSize))
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    try pngData.write(to: url, options: .atomic)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "HopClip/Resources/Assets.xcassets/AppIcon.appiconset", isDirectory: true)

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

var imagesJSON: [[String: String]] = []
for spec in specs {
    let targetURL = outputDir.appendingPathComponent(spec.filename)
    try renderPNG(pixelSize: spec.pixelSize, to: targetURL)
    imagesJSON.append([
        "filename": spec.filename,
        "idiom": "mac",
        "scale": "\(spec.scale)x",
        "size": "\(spec.sizePt)x\(spec.sizePt)"
    ])
}

let contents: [String: Any] = [
    "images": imagesJSON,
    "info": [
        "author": "xcode",
        "version": 1
    ]
]
let jsonData = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try jsonData.write(to: outputDir.appendingPathComponent("Contents.json"), options: .atomic)

print("Generated \(specs.count) AppIcon PNGs in \(outputDir.path)")
