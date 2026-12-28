import SwiftUI

struct PanelView: View {
    @ObservedObject var rec: Recorder

    private var isRecording: Bool { rec.phase == .recording }
    private var isIdle: Bool { rec.phase == .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            field("錄製來源") {
                HStack(spacing: 6) {
                    // 用 Menu（往下展開）而不是 Picker（會把目前選項對齊在按鈕上、從中間展開）：
                    // 每次打開都從最上面的「全部系統聲音」開始，目前選的那項打勾
                    Menu {
                        Picker("錄製來源", selection: $rec.selectedSourceKey) {
                            ForEach(rec.sources) { s in
                                Text(sourceTitle(s)).tag(s.key)
                                if s.isSystem && rec.sources.count > 1 { Divider() }
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        Text(rec.sources.first { $0.key == rec.selectedSourceKey }.map(sourceTitle) ?? "選擇來源")
                    }
                    Button { rec.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("重新整理 App 清單")
                }
                .disabled(!isIdle)
            }

            field("麥克風") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("一起錄我的麥克風", isOn: $rec.micEnabled)
                    Picker("麥克風裝置", selection: Binding(get: { rec.selectedMicUID ?? "" },
                                                        set: { rec.selectedMicUID = $0 })) {
                        ForEach(rec.mics) { m in Text(m.name).tag(m.uid) }
                    }
                    .labelsHidden()
                    .disabled(!rec.micEnabled)
                }
                .disabled(!isIdle)
            }

            VStack(spacing: 6) {
                LevelBar(label: "App", level: rec.appLevel, color: Color(nsColor: IconArt.appColor),
                         icon: "speaker.wave.2.fill", mutedIcon: "speaker.slash.fill",
                         muted: $rec.appMuted, canMute: isRecording,
                         help: "錄音中把來源靜音：這段不錄進檔案，你仍聽得到")
                LevelBar(label: "麥克風", level: rec.micLevel, color: Color(nsColor: IconArt.micColor),
                         icon: "mic.fill", mutedIcon: "mic.slash.fill",
                         muted: $rec.micMuted, canMute: isRecording && rec.micEnabled,
                         help: "錄音中把麥克風靜音：只是不錄進檔案，Teams 對方仍聽得到你")
                    .opacity(rec.micEnabled ? 1 : 0.35)
                if rec.everythingMuted {
                    Text(rec.micEnabled ? "兩邊都已靜音，目前錄到的是空白" : "來源已靜音，目前錄到的是空白")
                        .font(.caption).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .opacity(isRecording ? 1 : 0.5)

            Stepper(value: $rec.limitMinutes, in: Recorder.limitRange, step: Recorder.limitStep) {
                HStack {
                    Text("錄音上限").foregroundStyle(.secondary)
                    Text(formatLimit(rec.limitMinutes)).monospacedDigit()
                }
            }

            Button(action: rec.toggle) {
                HStack {
                    Image(systemName: isRecording ? "stop.fill" : "circle.fill")
                        .foregroundStyle(isRecording ? Color.white : Color.red)
                    Text(buttonTitle)
                }
                .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(isRecording ? .red : Color(nsColor: .controlColor))
            .foregroundStyle(isRecording ? Color.white : Color.primary)
            .disabled(rec.phase == .saving)
            .keyboardShortcut(.defaultAction)

            if let message = rec.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            footer
        }
        .padding(16)
        .frame(width: 320)
    }

    private func sourceTitle(_ s: AudioSource) -> String {
        s.isPlaying ? "\(s.name)　· 播放中" : s.name
    }

    private var buttonTitle: String {
        switch rec.phase {
        case .idle: return "開始錄音"
        case .recording: return "停止並存檔"
        case .saving: return "存檔中…"
        }
    }

    private var header: some View {
        // 錄音中把 App 名稱換成錄音狀態：這時最需要看到的是「有在錄、錄多久了」
        HStack(alignment: .firstTextBaseline) {
            if isRecording {
                Text("● 錄音中").font(.headline).foregroundStyle(.red)
                Spacer()
                Text("\(formatDuration(rec.elapsed)) / \(formatLimit(rec.limitMinutes))")
                    .font(.callout).monospacedDigit().foregroundStyle(.red)
            } else {
                Text("Audio Recording Assistant").font(.headline).lineLimit(1)
                Spacer()
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("開機時自動開啟", isOn: Binding(get: { rec.launchAtLogin }, set: { rec.setLaunchAtLogin($0) }))
            HStack {
                Button("打開錄音資料夾") {
                    try? FileManager.default.createDirectory(at: Storage.recordingsFolder, withIntermediateDirectories: true)
                    if let last = rec.lastSaved, FileManager.default.fileExists(atPath: last.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([last])
                    } else {
                        NSWorkspace.shared.open(Storage.recordingsFolder)
                    }
                }
                Spacer()
                Button("結束") {
                    if isRecording { rec.stop(.user) }
                    NSApp.terminate(nil)
                }
                .disabled(rec.phase == .saving)
            }
            .buttonStyle(.link)
        }
        .font(.callout)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }
}

private struct LevelBar: View {
    let label: String
    let level: Float
    let color: Color
    let icon: String
    let mutedIcon: String
    @Binding var muted: Bool
    let canMute: Bool
    let help: String

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    // 靜音時照樣跳動、改成灰色：聲音還在進來，只是沒錄進去
                    Capsule().fill(muted ? Color.secondary.opacity(0.5) : color)
                        .frame(width: max(0, geo.size.width * CGFloat(level)))
                }
            }
            .frame(height: 6)
            .animation(.linear(duration: 0.07), value: level)
            if muted {
                Text("已靜音").font(.caption).foregroundStyle(.red)
            }
            // 畫斜線＝靜音，跟 macOS、Teams 同一套慣例；靜音時用紅色，一眼看出「這路沒在錄」
            Button { muted.toggle() } label: {
                Image(systemName: muted ? mutedIcon : icon)
                    .foregroundStyle(muted ? Color.red : Color.secondary)
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .disabled(!canMute)
            .help(help)
        }
    }
}
