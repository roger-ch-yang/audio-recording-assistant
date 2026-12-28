import AppKit

/// 圖示的圖形：兩道聲波（上：App 的聲音，下：麥克風）從左邊進來，往右收攏成一條線，終點是一個圓點（錄好的檔案）。
/// 選單列圖示與 App 圖示共用這段畫法，確保兩者是同一個圖形。
enum IconArt {
    static let appColor = NSColor(srgbRed: 0.749, green: 0.353, blue: 0.949, alpha: 1)  // 紫：macOS「正在錄系統聲音」的指示色
    static let micColor = NSColor(srgbRed: 1.0, green: 0.624, blue: 0.039, alpha: 1)    // 橘：macOS「麥克風使用中」的指示色

    /// 在 rect 內畫出圖形。三段各自的顏色由呼叫端決定（選單列全用同一色）。
    static func draw(in rect: NSRect, lineWidth: CGFloat, upper: NSColor, lower: NSColor, merged: NSColor) {
        let w = rect.width, h = rect.height
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + x * w, y: rect.minY + y * h) }

        let mergeX: CGFloat = 0.6, midY: CGFloat = 0.5
        func wave(startY: CGFloat, phase: CGFloat) -> NSBezierPath {
            let path = NSBezierPath()
            let steps = 48
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = 0.06 + t * (mergeX - 0.06)
                let base = startY + (midY - startY) * (t * t * (3 - 2 * t))   // 平滑地收攏到中線
                let amp = 0.12 * pow(1 - t, 1.2)                                 // 越靠近匯合點，波越小
                let y = base + amp * sin(t * .pi * 5 + phase)
                i == 0 ? path.move(to: p(x, y)) : path.line(to: p(x, y))
            }
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            return path
        }

        upper.setStroke(); wave(startY: 0.82, phase: 0).stroke()
        lower.setStroke(); wave(startY: 0.18, phase: .pi).stroke()

        let dotR = lineWidth * 1.35
        let line = NSBezierPath()
        line.move(to: p(mergeX, midY))
        line.line(to: NSPoint(x: rect.minX + 0.90 * w - dotR, y: rect.minY + midY * h))
        line.lineWidth = lineWidth
        line.lineCapStyle = .round
        merged.setStroke(); line.stroke()

        let c = p(0.90, midY)
        merged.setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - dotR, y: c.y - dotR, width: dotR * 2, height: dotR * 2)).fill()
    }

    /// 選單列圖示。待命時是單色範本（系統自動配合淺色／深色選單列），錄音中整個變紅。
    static func menuBarImage(recording: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let color: NSColor = recording ? .systemRed : .black
            draw(in: rect.insetBy(dx: 0.5, dy: 1), lineWidth: 1.6, upper: color, lower: color, merged: color)
            return true
        }
        image.isTemplate = !recording
        return image
    }

    /// App 圖示（1024×1024，依 macOS 圖示格線留邊）。
    static func appIcon(pixels: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: pixels, height: pixels), flipped: false) { rect in
            let s = rect.width / 1024
            let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
            let bg = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
            NSGradient(starting: NSColor(srgbRed: 0.17, green: 0.17, blue: 0.19, alpha: 1),
                       ending: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1))!.draw(in: bg, angle: -90)
            draw(in: tile.insetBy(dx: 110 * s, dy: 150 * s), lineWidth: 46 * s,
                 upper: appColor, lower: micColor, merged: .white)
            return true
        }
    }
}
