import AppKit
import CoreGraphics
import Foundation

/// 生成超清 Retina macOS 风格 NTFS Kit Pro 图标并打包为完整多分辨率 Assets/AppIcon.icns
/// 包含全套 1x/2x Retina 分辨率块（ic10, ic09, ic14, ic08, ic13, ic07, ic12, icp5, ic11, icp4）
let fm = FileManager.default
let outputDir = URL(fileURLWithPath: "Assets", isDirectory: true)
try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

/// 在 1024x1024 母版画布上绘制超清图标，再以最高质量缩放到各目标像素尺寸（避免小字号锯齿与模糊）
func renderMaster1024() -> CGImage {
    let size = 1024
    let s = CGFloat(size)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("无法创建 1024x1024 绘图上下文")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 1. macOS Squircle 深午夜蓝底座
    let margin = s * 0.085
    let bgRect = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let corner = bgRect.width * 0.225
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // 柔和底座外阴影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.48))
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.11, blue: 0.20, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 底座深邃渐变 + 顶部微光
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let bgColors = [
        CGColor(red: 0.16, green: 0.22, blue: 0.35, alpha: 1.0),
        CGColor(red: 0.09, green: 0.13, blue: 0.23, alpha: 1.0),
        CGColor(red: 0.05, green: 0.08, blue: 0.15, alpha: 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.5, y: bgRect.maxY),
            end: CGPoint(x: s * 0.5, y: bgRect.minY),
            options: []
        )
    }

    // 柔和青绿底层环境光
    let glowColors = [
        CGColor(red: 0.12, green: 0.72, blue: 0.88, alpha: 0.22),
        CGColor(red: 0.12, green: 0.72, blue: 0.88, alpha: 0.0),
    ] as CFArray
    if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0]) {
        let c = CGPoint(x: s * 0.5, y: s * 0.52)
        ctx.drawRadialGradient(glow, startCenter: c, startRadius: 20, endCenter: c, endRadius: s * 0.42, options: [])
    }
    ctx.restoreGState()

    // 底座双层高光金属边框
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 0.62, green: 0.72, blue: 0.86, alpha: 0.55))
    ctx.setLineWidth(10.0)
    ctx.strokePath()
    ctx.restoreGState()

    // 2. 银色阳极氧化铝外接 SSD 机身
    let driveW = s * 0.52
    let driveH = s * 0.60
    let driveRect = CGRect(
        x: (s - driveW) / 2,
        y: (s - driveH) / 2 + 4,
        width: driveW,
        height: driveH
    )
    let driveCorner = driveW * 0.13
    let drivePath = CGPath(roundedRect: driveRect, cornerWidth: driveCorner, cornerHeight: driveCorner, transform: nil)

    // 机身立体投影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 48, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.62))
    ctx.addPath(drivePath)
    ctx.setFillColor(CGColor(red: 0.82, green: 0.85, blue: 0.89, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 机身拉丝金属主体渐变
    ctx.saveGState()
    ctx.addPath(drivePath)
    ctx.clip()
    let metalColors = [
        CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1.0),
        CGColor(red: 0.84, green: 0.87, blue: 0.91, alpha: 1.0),
        CGColor(red: 0.71, green: 0.75, blue: 0.80, alpha: 1.0),
    ] as CFArray
    if let metalGrad = CGGradient(colorsSpace: cs, colors: metalColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            metalGrad,
            start: CGPoint(x: driveRect.minX, y: driveRect.maxY),
            end: CGPoint(x: driveRect.maxX, y: driveRect.minY),
            options: []
        )
    }

    // 细腻金属拉丝纹理线
    ctx.setLineWidth(1.0)
    for yPos in stride(from: driveRect.minY, to: driveRect.maxY, by: 4.0) {
        let alpha: CGFloat = (Int(yPos) % 8 == 0) ? 0.045 : 0.02
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
        ctx.move(to: CGPoint(x: driveRect.minX, y: yPos))
        ctx.addLine(to: CGPoint(x: driveRect.maxX, y: yPos))
        ctx.strokePath()
    }
    ctx.restoreGState()

    // 机身清晰倒角高光描边
    ctx.saveGState()
    ctx.addPath(drivePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.75))
    ctx.setLineWidth(4.0)
    ctx.strokePath()
    ctx.restoreGState()

    // 机身底部 USB-C 接口凹槽
    let portW = driveW * 0.22
    let portH: CGFloat = 18.0
    let portRect = CGRect(x: s / 2 - portW / 2, y: driveRect.minY + 30, width: portW, height: portH)
    let portPath = CGPath(roundedRect: portRect, cornerWidth: portH / 2, cornerHeight: portH / 2, transform: nil)
    ctx.addPath(portPath)
    ctx.setFillColor(CGColor(red: 0.18, green: 0.21, blue: 0.26, alpha: 0.96))
    ctx.fillPath()

    // LED 指示灯
    let ledSize: CGFloat = 20.0
    let ledRect = CGRect(x: s / 2 - ledSize / 2, y: driveRect.minY + 72, width: ledSize, height: ledSize)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: CGColor(red: 0.18, green: 0.94, blue: 0.86, alpha: 0.95))
    ctx.setFillColor(CGColor(red: 0.62, green: 1.0, blue: 0.96, alpha: 1.0))
    ctx.fillEllipse(in: ledRect)
    ctx.restoreGState()

    // 3. 青蓝 & 翠绿双向读写环形箭头
    let center = CGPoint(x: s / 2, y: driveRect.midY + 62)
    let radius = driveW * 0.255
    let strokeW: CGFloat = 38.0

    func drawArcArrow(startDeg: CGFloat, endDeg: CGFloat, color: CGColor, glow: CGColor) {
        let startRad = startDeg * .pi / 180
        let endRad = endDeg * .pi / 180

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 24, color: glow)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(strokeW)
        ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: true)
        ctx.strokePath()

        let tip = CGPoint(x: center.x + cos(endRad) * radius, y: center.y + sin(endRad) * radius)
        let tangent = CGPoint(x: sin(endRad), y: -cos(endRad))
        let normal = CGPoint(x: cos(endRad), y: sin(endRad))
        let headLen = strokeW * 1.48
        let headWid = strokeW * 1.08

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

    drawArcArrow(
        startDeg: 198,
        endDeg: 42,
        color: CGColor(red: 0.05, green: 0.66, blue: 0.98, alpha: 1.0),
        glow: CGColor(red: 0.05, green: 0.72, blue: 1.0, alpha: 0.65)
    )
    drawArcArrow(
        startDeg: 18,
        endDeg: 222,
        color: CGColor(red: 0.10, green: 0.78, blue: 0.46, alpha: 1.0),
        glow: CGColor(red: 0.10, green: 0.85, blue: 0.52, alpha: 0.65)
    )

    // 4. 清晰锐利的激光蚀刻 "NTFS" 字样
    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = nsCtx

    let font = NSFont.systemFont(ofSize: 108, weight: .heavy)
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -2)
    shadow.shadowBlurRadius = 2
    shadow.shadowColor = NSColor(white: 1.0, alpha: 0.55)

    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(calibratedRed: 0.15, green: 0.20, blue: 0.28, alpha: 0.95),
        .kern: 9.0,
        .shadow: shadow,
    ]
    let label = NSAttributedString(string: "NTFS", attributes: attrs)
    let textSize = label.size()
    label.draw(at: NSPoint(x: (s - textSize.width) / 2, y: driveRect.minY + 112))
    NSGraphicsContext.restoreGraphicsState()

    guard let master = ctx.makeImage() else {
        fatalError("无法生成 1024x1024 母版图像")
    }
    return master
}

func downsamplePNG(master: CGImage, targetSize: Int) -> Data {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: targetSize,
        height: targetSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("无法创建缩放上下文")
    }
    ctx.interpolationQuality = .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: targetSize, height: targetSize))
    guard let scaled = ctx.makeImage() else {
        fatalError("缩放失败")
    }
    let rep = NSBitmapImageRep(cgImage: scaled)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("PNG 编码失败")
    }
    return png
}

let master = renderMaster1024()

// 完整 macOS Retina ICNS 分辨率块：
// ic10=512@2x(1024), ic09=512@1x, ic14=256@2x(512), ic08=256@1x,
// ic13=128@2x(256), ic07=128@1x, ic12=32@2x(64), icp5=32@1x, ic11=16@2x(32), icp4=16@1x
let icnsChunks: [(String, Int)] = [
    ("ic10", 1024),
    ("ic09", 512),
    ("ic14", 512),
    ("ic08", 256),
    ("ic13", 256),
    ("ic07", 128),
    ("ic12", 64),
    ("icp5", 32),
    ("ic11", 32),
    ("icp4", 16),
]

var pngCache: [Int: Data] = [:]
var body = Data()
for (fourCC, px) in icnsChunks {
    let png = pngCache[px] ?? {
        let data = downsamplePNG(master: master, targetSize: px)
        pngCache[px] = data
        return data
    }()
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
print("已生成超清 Retina 图标: \(icnsURL.path) (\(icnsData.count) bytes, 含全部 1x/2x Retina 块)")
