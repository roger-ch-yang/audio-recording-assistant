import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: MenuBarPanel!
    private let recorder = Recorder()
    private var bag: Set<AnyCancellable> = []
    private var pendingTerminate = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.shared.setup()
        Log.info("launched")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.imagePosition = .imageLeading
        updateStatusItem()

        panel = MenuBarPanel(content: PanelView(rec: recorder))

        recorder.$phase.combineLatest(recorder.$elapsed)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &bag)

        recorder.$phase
            .filter { $0 == .idle }
            .sink { [weak self] _ in
                guard let self, self.pendingTerminate else { return }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            .store(in: &bag)

        recorder.enableLaunchAtLoginOnFirstRun()

        // 上次沒存完的錄音（當機、沒電）在背景補存
        Task.detached(priority: .utility) {
            let recovered = Finalizer.recoverLeftovers()
            for url in recovered {
                await MainActor.run {
                    Notifier.shared.post("已復原上次未存完的錄音", url.lastPathComponent, file: url)
                }
            }
        }

        SelfTest.runIfRequested(recorder)
        // 開發用：把面板畫成圖片（淺色、深色各一張）供檢查，畫完就結束
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-panel"), i + 1 < args.count {
            // 加 --render-muted 可看兩路都靜音時的樣子
            if args.contains("--render-muted") { recorder.appMuted = true; recorder.micMuted = true }
            renderPanel(to: args[i + 1])
            NSApp.terminate(nil)
        }
    }

    /// 錄音中被要求結束（按「結束」、登出、關機）：先停止並存好檔再結束。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch recorder.phase {
        case .idle: return .terminateNow
        case .recording: recorder.stop(.user); fallthrough
        case .saving: pendingTerminate = true; return .terminateLater
        }
    }

    private func renderPanel(to dir: String) {
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let view = NSHostingView(rootView: PanelView(rec: recorder))
            view.appearance = NSAppearance(named: appearance)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = view.appearance
            window.backgroundColor = appearance == .aqua ? .windowBackgroundColor : NSColor(white: 0.17, alpha: 1)
            window.contentView = view
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/panel-\(name).png"))
        }
    }

    @objc private func togglePopover() {
        if panel.isVisible {
            panel.hide()
        } else if let button = statusItem.button {
            recorder.refresh()
            panel.show(below: button)
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let recording = recorder.phase == .recording
        button.image = IconArt.menuBarImage(recording: recording)
        switch recorder.phase {
        case .idle:
            button.attributedTitle = NSAttributedString(string: "")
        case .recording:
            button.attributedTitle = NSAttributedString(
                string: " " + formatDuration(recorder.elapsed),
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)])
        case .saving:
            button.attributedTitle = NSAttributedString(
                string: " 存檔中", attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
        }
        button.toolTip = recording ? "Audio Recording Assistant：錄音中" : "Audio Recording Assistant"
    }
}
