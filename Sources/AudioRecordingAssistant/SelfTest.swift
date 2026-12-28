import AppKit

/// 開發用的自動測試：`open -a "Audio Recording Assistant" --args --selftest 8 [--source <bundleID>|system] [--mic|--no-mic]`
/// 啟動後直接錄指定秒數、存檔，把結果寫進 log 後結束。不影響一般使用。
/// 測靜音：`--mute app:2-4 --mute mic:3-5`（第 2～4 秒把來源靜音、第 3～5 秒把麥克風靜音）
enum SelfTest {
    @MainActor
    static func runIfRequested(_ rec: Recorder) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count, let seconds = Double(args[i + 1]) else { return }
        if let s = args.firstIndex(of: "--source"), s + 1 < args.count { rec.selectedSourceKey = args[s + 1] }
        if args.contains("--mic") { rec.micEnabled = true }
        if args.contains("--no-mic") { rec.micEnabled = false }
        rec.refresh()
        Log.info("selftest: sources=\(rec.sources.map { "\($0.key)\($0.isPlaying ? "*" : "")" }) mics=\(rec.mics.map(\.name))")
        Task { @MainActor in
            await rec.start()
            guard rec.phase == .recording else {
                Log.info("selftest: failed to start: \(rec.message ?? "?")"); NSApp.terminate(nil); return
            }
            for (j, a) in args.enumerated() where a == "--mute" && j + 1 < args.count {
                let parts = args[j + 1].split(separator: ":")
                let range = parts.last?.split(separator: "-").compactMap { Double($0) } ?? []
                guard parts.count == 2, range.count == 2 else { continue }
                let isApp = parts[0] == "app"
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(range[0]))
                    if isApp { rec.appMuted = true } else { rec.micMuted = true }
                    Log.info("selftest: everythingMuted=\(rec.everythingMuted)")
                    try? await Task.sleep(for: .seconds(range[1] - range[0]))
                    if isApp { rec.appMuted = false } else { rec.micMuted = false }
                }
            }
            try? await Task.sleep(for: .seconds(seconds))
            rec.stop(.user)
            while rec.phase != .idle { try? await Task.sleep(for: .milliseconds(100)) }
            Log.info("selftest: saved=\(rec.lastSaved?.path ?? "nil") message=\(rec.message ?? "")")
            NSApp.terminate(nil)
        }
    }
}
