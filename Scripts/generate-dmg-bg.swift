import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate-dmg-bg.swift <output.png> [preview.png]\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let previewPath = CommandLine.arguments.count >= 3 ? CommandLine.arguments[2] : nil

let width = 1320   // 660pt @2x Retina
let height = 880   // 440pt @2x Retina

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

let w = CGFloat(width)
let h = CGFloat(height)

// 深午夜蓝到深石板靛青渐变（与 NTFSKitProto 图标风格统一）
let bgColors = [
    CGColor(red: 0.04, green: 0.06, blue: 0.12, alpha: 1.0),
    CGColor(red: 0.07, green: 0.10, blue: 0.18, alpha: 1.0),
    CGColor(red: 0.03, green: 0.05, blue: 0.10, alpha: 1.0),
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
}

// 左侧青蓝环境光晕（呼应读取箭头）
let orb1Colors = [
    CGColor(red: 0.10, green: 0.62, blue: 0.94, alpha: 0.22),
    CGColor(red: 0.10, green: 0.62, blue: 0.94, alpha: 0.0),
] as CFArray
if let orb1 = CGGradient(colorsSpace: colorSpace, colors: orb1Colors, locations: [0.0, 1.0]) {
    let c = CGPoint(x: w * 0.29, y: h * 0.56)
    ctx.drawRadialGradient(orb1, startCenter: c, startRadius: 0, endCenter: c, endRadius: w * 0.34, options: [])
}

// 右侧翡翠绿环境光晕（呼应写入箭头）
let orb2Colors = [
    CGColor(red: 0.14, green: 0.76, blue: 0.48, alpha: 0.18),
    CGColor(red: 0.14, green: 0.76, blue: 0.48, alpha: 0.0),
] as CFArray
if let orb2 = CGGradient(colorsSpace: colorSpace, colors: orb2Colors, locations: [0.0, 1.0]) {
    let c = CGPoint(x: w * 0.73, y: h * 0.50)
    ctx.drawRadialGradient(orb2, startCenter: c, startRadius: 0, endCenter: c, endRadius: w * 0.32, options: [])
}

// 左右毛玻璃圆角卡片槽：对应 Finder 坐标 (205, 196) 和 (455, 196) -> CG y = 880 - 392 = 488
let leftCenter = CGPoint(x: 410, y: 488)
let rightCenter = CGPoint(x: 910, y: 488)

for center in [leftCenter, rightCenter] {
    let cardRect = CGRect(x: center.x - 140, y: center.y - 140, width: 280, height: 280)
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 44, cornerHeight: 44, transform: nil)
    ctx.addPath(cardPath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.045))
    ctx.fillPath()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.12))
    ctx.setLineWidth(2.0)
    ctx.strokePath()
}

// 中间精致的青蓝向右箭头
let arrowY: CGFloat = 488
let arrowStartX: CGFloat = 590
let arrowEndX: CGFloat = 730
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 14, color: CGColor(red: 0.15, green: 0.72, blue: 0.96, alpha: 0.45))
ctx.setStrokeColor(CGColor(red: 0.36, green: 0.80, blue: 0.96, alpha: 0.90))
ctx.setLineWidth(7.0)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: arrowStartX, y: arrowY))
ctx.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
ctx.move(to: CGPoint(x: arrowEndX - 24, y: arrowY + 22))
ctx.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
ctx.addLine(to: CGPoint(x: arrowEndX - 24, y: arrowY - 22))
ctx.strokePath()
ctx.restoreGState()

// 顶部标题与底部中文安装提示
NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = nsCtx

let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 44, weight: .semibold),
    .foregroundColor: NSColor(white: 0.96, alpha: 0.96),
]
let titleStr = NSAttributedString(string: "NTFS Kit Pro", attributes: titleAttrs)
let titleSize = titleStr.size()
titleStr.draw(at: NSPoint(x: (w - titleSize.width) / 2, y: h - 135))

let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 24, weight: .regular),
    .foregroundColor: NSColor(white: 0.82, alpha: 0.76),
]
let subStr = NSAttributedString(string: "拖动 NTFS Kit Pro 到「应用程序」文件夹即可安装", attributes: subAttrs)
let subSize = subStr.size()
subStr.draw(at: NSPoint(x: (w - subSize.width) / 2, y: 118))

NSGraphicsContext.restoreGraphicsState()

guard let cgImg = ctx.makeImage() else {
    fatalError("Failed to render DMG background image")
}

func writePNG(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create PNG destination at \(path)")
    }
    let props: CFDictionary = [
        kCGImagePropertyDPIWidth: 144,
        kCGImagePropertyDPIHeight: 144,
    ] as CFDictionary
    CGImageDestinationAddImage(dest, image, props)
    CGImageDestinationFinalize(dest)
}

writePNG(cgImg, to: outputPath)
if let previewPath {
    writePNG(cgImg, to: previewPath)
}
print("Generated DMG background: \(outputPath)")
