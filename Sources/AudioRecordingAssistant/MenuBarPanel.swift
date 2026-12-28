import AppKit
import SwiftUI

/// 從選單列圖示下方展開的面板，行為跟其他選單列工具一致：
/// - 出現在選單列正下方、留一點間距，不蓋到選單列
/// - 內容變高（例如出現提示訊息）時往下長，頂端位置不動
/// - 點面板以外的地方或按 Esc 就收起來
@MainActor
final class MenuBarPanel: NSPanel {
    static let gapBelowMenuBar: CGFloat = 6

    /// 面板頂端要對齊的螢幕座標（nil 代表還沒定位）
    private var anchorTop: CGFloat?
    private var outsideClickMonitor: Any?
    private var escMonitor: Any?

    init<Content: View>(content: Content) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        let root = content
            .background(VisualEffectBackground())
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        contentView = NSHostingView(rootView: root)
    }

    override var canBecomeKey: Bool { true }

    /// 內容改變大小時，系統會呼叫這裡：維持頂端位置，讓面板往下長。
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var rect = frameRect
        if let anchorTop { rect.origin.y = anchorTop - rect.height }
        super.setFrame(rect, display: flag)
    }

    func show(below button: NSStatusBarButton) {
        guard let buttonWindow = button.window, let hosting = contentView else { return }
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (buttonWindow.screen ?? NSScreen.main)?.frame ?? .zero
        let size = hosting.fittingSize

        anchorTop = buttonRect.minY - Self.gapBelowMenuBar
        // 左緣對齊圖示；靠近螢幕右緣時往左推，不超出螢幕
        let x = min(max(buttonRect.minX, screen.minX + 8), screen.maxX - size.width - 8)
        setFrame(NSRect(x: x, y: 0, width: size.width, height: size.height), display: true)

        makeKeyAndOrderFront(nil)
        NSApp.activate()

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.isVisible else { return event }   // 53 = Esc
            self.hide()
            return nil
        }
    }

    func hide() {
        orderOut(nil)
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        if let m = escMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
        escMonitor = nil
    }
}

/// 跟系統選單一樣的半透明毛玻璃背景，自動配合淺色／深色模式。
private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
