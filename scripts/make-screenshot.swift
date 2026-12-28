// 替面板截圖加上底色，做成 README 用的圖（深色、淺色網頁都看得清楚）。
// 用法：swift scripts/make-screenshot.swift <--render-panel 產生的 panel-light.png> docs/screenshot-1.0.png
// 底色取自 App 圖示：紫＝App 的聲音，橘＝麥克風，兩色融合＝錄成同一個檔案。
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let src = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: args[1]))) else {
    fatalError("用法：swift make-screenshot.swift <輸入.png> <輸出.png>")
}
let w = CGFloat(src.pixelsWide), h = CGFloat(src.pixelsHigh), pad: CGFloat = 96
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(w + pad * 2), height: Int(h + pad * 2), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!   // 不透明
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

let purple = NSColor(srgbRed: 0.749, green: 0.353, blue: 0.949, alpha: 1)   // 與 IconArt.appColor 相同
let orange = NSColor(srgbRed: 1.0, green: 0.624, blue: 0.039, alpha: 1)     // 與 IconArt.micColor 相同
NSGradient(starting: purple, ending: orange)!.draw(in: NSRect(x: 0, y: 0, width: w + pad * 2, height: h + pad * 2), angle: -55)

let card = NSRect(x: pad, y: pad, width: w, height: h)
let shape = NSBezierPath(roundedRect: card, xRadius: 28, yRadius: 28)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 40, color: NSColor.black.withAlphaComponent(0.3).cgColor)
NSColor.white.setFill(); shape.fill()
ctx.restoreGState()
shape.addClip()
ctx.draw(src.cgImage!, in: card)

let out = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
