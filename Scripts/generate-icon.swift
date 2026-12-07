import AppKit
import CoreGraphics
import Foundation

/// 生成匹配 macOS 风格的 NTFSKitProto 1024x1024 矢量图标并打包为 Assets/AppIcon.icns
let fm = FileManager.default
let outputDir = URL(fileURLWithPath: "Assets", isDirectory: true)
let iconsetDir = outputDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func renderIconPNG(size: Int) -> Data {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("无法创建位图上下文")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. macOS Squircle 背景（深午夜蓝到靛青渐变）
    let margin = s * 0.08
    let bgRect = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let corner = bgRect.width * 0.225
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let cs = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(red: 0.14, green: 0.19, blue: 0.30, alpha: 1.0),
        CGColor(red: 0.08, green: 0.11, blue: 0.20, alpha: 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.5, y: bgRect.maxY),
            end: CGPoint(x: s * 0.5, y: bgRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // 细腻金属外描边
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 0.55, green: 0.64, blue: 0.78, alpha: 0.45))
    ctx.setLineWidth(max(1.5, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // 2. 银色阳极氧化铝外接 SSD 机身
    let driveW = s * 0.52
    let driveH = s * 0.58
    let driveRect = CGRect(
        x: (s - driveW) / 2,
        y: (s - driveH) / 2 + s * 0.01,
        width: driveW,
        height: driveH
    )
    let driveCorner = driveW * 0.14
    let drivePath = CGPath(roundedRect: driveRect, cornerWidth: driveCorner, cornerHeight: driveCorner, transform: nil)

    // 机身投影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.03), blur: s * 0.06, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
    ctx.addPath(drivePath)
    ctx.setFillColor(CGColor(red: 0.80, green: 0.83, blue: 0.87, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 机身金属拉丝渐变
    ctx.saveGState()
    ctx.addPath(drivePath)
    ctx.clip()
    let metalColors = [
        CGColor(red: 0.93, green: 0.95, blue: 0.97, alpha: 1.0),
        CGColor(red: 0.78, green: 0.81, blue: 0.85, alpha: 1.0),
        CGColor(red: 0.64, green: 0.68, blue: 0.73, alpha: 1.0),
    ] as CFArray
    if let metalGrad = CGGradient(colorsSpace: cs, colors: metalColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            metalGrad,
            start: CGPoint(x: driveRect.minX, y: driveRect.maxY),
            end: CGPoint(x: driveRect.maxX, y: driveRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // 机身底部 USB-C 槽与状态 LED
    let portW = driveW * 0.20
    let portH = max(2.0, s * 0.018)
    let portRect = CGRect(x: s / 2 - portW / 2, y: driveRect.minY + s * 0.035, width: portW, height: portH)
    let portPath = CGPath(roundedRect: portRect, cornerWidth: portH / 2, cornerHeight: portH / 2, transform: nil)
    ctx.addPath(portPath)
    ctx.setFillColor(CGColor(red: 0.22, green: 0.25, blue: 0.30, alpha: 0.95))
    ctx.fillPath()

    // LED 指示灯
    let ledSize = max(2.0, s * 0.022)
    let ledRect = CGRect(x: s / 2 - ledSize / 2, y: driveRect.minY + s * 0.085, width: ledSize, height: ledSize)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.02, color: CGColor(red: 0.20, green: 0.92, blue: 0.85, alpha: 0.9))
    ctx.setFillColor(CGColor(red: 0.55, green: 0.98, blue: 0.95, alpha: 1.0))
    ctx.fillEllipse(in: ledRect)
    ctx.restoreGState()

    // 3. 青蓝 & 翠绿双向读写环形箭头
    let center = CGPoint(x: s / 2, y: driveRect.midY + s * 0.035)
    let radius = driveW * 0.25
    let strokeW = max(2.0, s * 0.042)

    func drawArcArrow(startDeg: CGFloat, endDeg: CGFloat, color: CGColor, glow: CGColor) {
        let startRad = startDeg * .pi / 180
        let endRad = endDeg * .pi / 180

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: s * 0.025, color: glow)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(strokeW)
        ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: true)
        ctx.strokePath()

        // 箭头三角形（沿顺时针切线方向）
        let tip = CGPoint(x: center.x + cos(endRad) * radius, y: center.y + sin(endRad) * radius)
        let tangent = CGPoint(x: sin(endRad), y: -cos(endRad))
        let normal = CGPoint(x: cos(endRad), y: sin(endRad))
        let headLen = strokeW * 1.45
        let headWid = strokeW * 1.05

        let p1 = CGPoint(x: tip.x + tangent.x * headLen * 0.45, y: tip.y + tangent.y * headLen * 0.45)
        let p2 = CGPoint(x: tip.x - tangent.x * headLen * 0.55 + normal.x * headWid, y: tip.y - tangent.y * headLen * 0.55 + normal.y * headWid)
        let p3 = CGPoint(x: tip.x - tangent.x * headLen * 0.55 - normal.x * headWid, y: tip.y - tangent.y * headLen * 0.55 - normal.y * headWid)

        ctx.setFillColor(color)
        ctx.beginPath()
        ctx.move(to: p1)
        ctx.addLine(to: p2)
        ctx.addLine(to: p3)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 上半弧：电光青蓝（读/同步）
    drawArcArrow(
        startDeg: 198,
        endDeg: 42,
        color: CGColor(red: 0.07, green: 0.68, blue: 0.98, alpha: 1.0),
        glow: CGColor(red: 0.07, green: 0.72, blue: 1.0, alpha: 0.65)
    )
    // 下半弧：翡翠绿（写入）
    drawArcArrow(
        startDeg: 18,
        endDeg: 222,
        color: CGColor(red: 0.13, green: 0.78, blue: 0.48, alpha: 1.0),
        glow: CGColor(red: 0.13, green: 0.85, blue: 0.52, alpha: 0.65)
    )

    // 4. 机身激光蚀刻风格 "NTFS" 字样
    if size >= 64 {
        let fontSize = driveW * 0.19
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(calibratedRed: 0.16, green: 0.21, blue: 0.29, alpha: 0.92),
            .kern: fontSize * 0.08,
        ]
        let label = NSAttributedString(string: "NTFS", attributes: attrs)
        let textSize = label.size()
        let textOrigin = CGPoint(
            x: (s - textSize.width) / 2,
            y: driveRect.minY + s * 0.125
        )
        label.draw(at: textOrigin)
    }

    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("无法编码 PNG")
    }
    return png
}

// 直接打包标准 Apple ICNS 容器（ic10=1024, ic09=512, ic08=256, ic07=128, ic12=64, ic11=32, icp4=16）
let icnsChunks: [(String, Int)] = [
    ("ic10", 1024),
    ("ic09", 512),
    ("ic08", 256),
    ("ic07", 128),
    ("ic12", 64),
    ("ic11", 32),
    ("icp4", 16),
]

var body = Data()
for (fourCC, px) in icnsChunks {
    let png = renderIconPNG(size: px)
    var chunkSize = UInt32(8 + png.count).bigEndian
    body.append(contentsOf: fourCC.utf8)
    withUnsafeBytes(of: &chunkSize) { body.append(contentsOf: $0) }
    body.append(png)
}

var icnsData = Data()
icnsData.append(contentsOf: "icns".utf8)
var totalSize = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalSize) { icnsData.append(contentsOf: $0) }
icnsData.append(body)

let icnsURL = outputDir.appendingPathComponent("AppIcon.icns")
try icnsData.write(to: icnsURL)
try? fm.removeItem(at: iconsetDir)
print("已生成 macOS 应用图标: \(icnsURL.path) (\(icnsData.count) bytes)")
