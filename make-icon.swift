// 生成 AppIcon.icns：耳机 + 声波，扁平几何风格
// 用法: swift make-icon.swift

import AppKit
import CoreGraphics

let outDir = "AppIcon.iconset"
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]

func render(_ px: Int) -> Data? {
    let size = CGFloat(px)
    let scale = size / 1024.0
    guard let ctx = CGContext(data: nil, width: px, height: px,
                              bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: scale, y: scale)

    // 圆角底板
    let inset: CGFloat = 8
    let rect = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let plate = CGPath(roundedRect: rect, cornerWidth: 224, cornerHeight: 224, transform: nil)
    ctx.saveGState()
    ctx.addPath(plate)
    ctx.clip()
    let colors = [
        CGColor(red: 0.086, green: 0.541, blue: 0.596, alpha: 1),
        CGColor(red: 0.031, green: 0.318, blue: 0.380, alpha: 1),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 0, y: 0), options: [])
    }
    ctx.restoreGState()

    // 图形整体放大并垂直居中（原始 bbox 中心约 (512, 643)）
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 1.22, y: 1.22)
    ctx.translateBy(x: -512, y: -643)

    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineCap(.round)

    // 头梁
    ctx.setLineWidth(76)
    ctx.addArc(center: CGPoint(x: 512, y: 600), radius: 288,
               startAngle: .pi, endAngle: 0, clockwise: true)
    ctx.strokePath()

    // 两侧耳罩
    for cx in [CGFloat(224), CGFloat(800)] {
        let cup = CGRect(x: cx - 76, y: 400, width: 152, height: 258)
        ctx.addPath(CGPath(roundedRect: cup, cornerWidth: 76, cornerHeight: 76, transform: nil))
        ctx.fillPath()
    }

    // 中间声波
    let heights: [CGFloat] = [56, 118, 176, 118, 56]
    for (i, h) in heights.enumerated() {
        let x = CGFloat(392 + i * 52)
        let bar = CGRect(x: x, y: 660 - h / 2, width: 28, height: h)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.fillPath()
    }

    guard let cg = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cg)
    return rep.representation(using: .png, properties: [:])
}

try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
for (px, name) in sizes {
    guard let data = render(px) else {
        print("渲染失败 \(px)")
        exit(1)
    }
    try data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
print("已生成 \(sizes.count) 个尺寸")
