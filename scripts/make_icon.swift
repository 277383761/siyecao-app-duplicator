import AppKit

// 生成 1024x1024 的 App 图标：绿色四叶草 + “+1” 徽章
// 注意：swift 解释器会把脚本参数改写，这里从所有参数中挑出 .png 路径
let pngArgument = CommandLine.arguments.last { $0.hasSuffix(".png") }
let outputPath = pngArgument ?? "icon_1024.png"
let size = 1024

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
) else {
    FileHandle.standardError.write("无法创建位图\n".data(using: .utf8)!)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

let full = NSRect(x: 0, y: 0, width: size, height: size)
NSColor.clear.setFill()
full.fill()

let bgRect = full.insetBy(dx: 32, dy: 32)
let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 220, yRadius: 220)
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.27, green: 0.76, blue: 0.50, alpha: 1),
    NSColor(calibratedRed: 0.05, green: 0.32, blue: 0.21, alpha: 1)
])!
gradient.draw(in: bgPath, angle: -60)

// 四叶草
NSColor.white.withAlphaComponent(0.95).setFill()
let center = NSPoint(x: 512, y: 512)
let lobeRadius: CGFloat = 140
let lobeOffset: CGFloat = 132
for (dx, dy) in [(0.0, lobeOffset), (0.0, -lobeOffset), (-lobeOffset, 0.0), (lobeOffset, 0.0)] {
    let rect = NSRect(
        x: center.x + dx - lobeRadius,
        y: center.y + dy - lobeRadius,
        width: lobeRadius * 2,
        height: lobeRadius * 2
    )
    NSBezierPath(ovalIn: rect).fill()
}
NSBezierPath(ovalIn: NSRect(x: center.x - 120, y: center.y - 120, width: 240, height: 240)).fill()

// 右下角 +1 徽章
let badgeRect = NSRect(x: 636, y: 76, width: 300, height: 300)
NSColor.white.setFill()
NSBezierPath(ovalIn: badgeRect).fill()

let paragraph = NSMutableParagraphStyle()
paragraph.alignment = .center
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 138, weight: .heavy),
    .foregroundColor: NSColor(calibratedRed: 0.05, green: 0.32, blue: 0.21, alpha: 1),
    .paragraphStyle: paragraph
]
let text = "+1" as NSString
let textSize = text.size(withAttributes: attrs)
text.draw(
    in: NSRect(x: badgeRect.minX, y: badgeRect.midY - textSize.height / 2 + 10, width: badgeRect.width, height: textSize.height),
    withAttributes: attrs
)

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write("无法生成 PNG\n".data(using: .utf8)!)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outputPath))
