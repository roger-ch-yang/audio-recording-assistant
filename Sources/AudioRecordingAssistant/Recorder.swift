import AVFoundation
import AppKit
import Combine
import ServiceManagement

@MainActor
final class Recorder: ObservableObject {
    enum Phase: Equatable { case idle, recording, saving }
    enum StopReason { case user, limit, sourceQuit, failure(String) }

    // 設定（會記住）
    @Published var selectedSourceKey: String { didSet { defaults.set(selectedSourceKey, forKey: "sourceKey") } }
    @Published var micEnabled: Bool { didSet { defaults.set(micEnabled, forKey: "micEnabled") } }
    @Published var selectedMicUID: String? { didSet { defaults.set(selectedMicUID, forKey: "micUID") } }
    @Published var limitMinutes: Int {
        didSet {
            defaults.set(limitMinutes, forKey: "limitMinutes")
            if remaining > 5 * 60 { warnedNearLimit = false }   // 錄音中把上限調高，就重新提醒
        }
    }
    @Published var launchAtLogin: Bool = false

    // 狀態
    @Published private(set) var sources: [AudioSource] = [.system]
    @Published private(set) var mics: [InputDevice] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var appLevel: Float = 0
    @Published private(set) var micLevel: Float = 0
    @Published var message: String?
    /// 錄音中把來源／麥克風靜音（不寫進檔案）。每次開始錄音都重設為沒靜音，不記住。
    @Published var appMuted = false {
        didSet { guard appMuted != oldValue else { return }; engine?.appMuted = appMuted; Log.info("app muted=\(appMuted)") }
    }
    @Published var micMuted = false {
        didSet { guard micMuted != oldValue else { return }; engine?.micMuted = micMuted; Log.info("mic muted=\(micMuted)") }
    }
    /// 目前錄進檔案的全是空白（該錄的每一路都靜音了）
    var everythingMuted: Bool { phase == .recording && appMuted && (micMuted || micUIDInUse == nil) }
    @Published private(set) var lastSaved: URL?

    static let limitRange = 30...480
    static let limitStep = 30

    private let defaults = UserDefaults.standard
    private var engine: CaptureEngine?
    private var file: RawRecording?
    private var startedAt: Date?
    private var recordingSource: AudioSource?
    private var timer: Timer?
    private var warnedNearLimit = false
    private var quitObserver: NSObjectProtocol?
    private var micUIDInUse: String?
    private var lastReconnectAttempt = Date.distantPast
    private var reconnectCount = 0
    private var lastAudioSeen: Date?

    /// 超過這麼多秒沒收到任何聲音，就判定錄音卡住、自動重新連接。
    /// 正常錄音時即使一片安靜，系統也會持續送「無聲」進來，所以不會誤判。
    static let stallSeconds: TimeInterval = 3

    var remaining: TimeInterval { TimeInterval(limitMinutes * 60) - elapsed }
    var selectedSource: AudioSource? { sources.first { $0.key == selectedSourceKey } }

    init() {
        selectedSourceKey = defaults.string(forKey: "sourceKey") ?? AudioSource.systemKey
        micEnabled = defaults.object(forKey: "micEnabled") as? Bool ?? true
        selectedMicUID = defaults.string(forKey: "micUID")
        let saved = defaults.integer(forKey: "limitMinutes")
        limitMinutes = Self.limitRange.contains(saved) ? saved : 120
        launchAtLogin = SMAppService.mainApp.status == .enabled
        DeviceLog.watch()
        refresh()
    }

    // MARK: 清單

    func refresh() {
        guard phase == .idle else { return }
        sources = listAudioSources()
        mics = listInputDevices()
        // 選的 App 沒在跑時，清單裡仍保留它（標示未開啟），避免選擇被悄悄換掉
        if selectedSource == nil, selectedSourceKey != AudioSource.systemKey {
            let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: selectedSourceKey)
                .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? selectedSourceKey
            sources.append(AudioSource(key: selectedSourceKey, name: "\(name)（未開啟）", pid: nil,
                                       bundleIDs: [selectedSourceKey], processObjects: [], isPlaying: false))
        }
        // 麥克風預設用 MacBook 內建麥克風（避免 AirPods 切到通話音質）
        if selectedMicUID == nil || !mics.contains(where: { $0.uid == selectedMicUID }) {
            selectedMicUID = (mics.first(where: \.isBuiltIn) ?? mics.first)?.uid
        }
    }

    // MARK: 開機自動開啟

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "無法變更開機自動開啟：\(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// 第一次啟動時預設打開「開機自動開啟」。
    func enableLaunchAtLoginOnFirstRun() {
        guard !defaults.bool(forKey: "didSetupLoginItem") else { return }
        defaults.set(true, forKey: "didSetupLoginItem")
        setLaunchAtLogin(true)
    }

    // MARK: 錄音

    func toggle() {
        switch phase {
        case .idle: Task { await start() }
        case .recording: stop(.user)
        case .saving: break
        }
    }

    func start() async {
        guard phase == .idle else { return }
        message = nil
        guard let source = selectedSource, source.isSystem || source.pid != nil else {
            message = "要錄的 App 目前沒有開啟。請先打開它，或改選「全部系統聲音」。"
            return
        }
        var micUID: String? = nil
        if micEnabled {
            guard await ensureMicPermission() else {
                message = "沒有麥克風權限。請到「系統設定 › 隱私權與安全性 › 麥克風」打開 Audio Recording Assistant，或先關掉麥克風開關。"
                return
            }
            micUID = selectedMicUID
        }

        appMuted = false
        micMuted = false
        do {
            let micUID = micUID.flatMap(Self.availableMic)
            let engine = try CaptureEngine(source: source, micUID: micUID)
            let now = Date()
            let file = try RawRecording(sampleRate: engine.sampleRate, sourceName: source.name, startedAt: now)
            try connect(engine, to: file)
            self.file = file
            self.startedAt = now
            self.recordingSource = source
            self.micUIDInUse = micUID
            elapsed = 0
            warnedNearLimit = false
            reconnectCount = 0
            lastReconnectAttempt = now
            lastAudioSeen = nil
            phase = .recording
            watchSourceQuit(source)
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            Log.info("recording started source=\(source.key) mic=\(micUID ?? "off") | \(DeviceLog.snapshot())")
        } catch {
            Log.info("start failed: \(error) | \(DeviceLog.snapshot())")
            message = "無法開始錄音：\(error.localizedDescription)"
        }
    }

    private func connect(_ engine: CaptureEngine, to file: RawRecording) throws {
        engine.onAudio = { [file] bytes in file.append(bytes) }
        engine.appMuted = appMuted   // 自動重新連接後，靜音狀態照舊
        engine.micMuted = micMuted
        engine.onLevels = { [weak self] app, mic in
            guard let self else { return }
            self.appLevel = Self.meter(app, previous: self.appLevel)
            self.micLevel = Self.meter(mic, previous: self.micLevel)
        }
        try engine.start()
        self.engine = engine
    }

    /// 選的麥克風還在就用它；不在了（例如 AirPods 斷線）就改用內建麥克風。
    private static func availableMic(_ uid: String) -> String? {
        let mics = listInputDevices()
        if mics.contains(where: { $0.uid == uid }) { return uid }
        return (mics.first(where: \.isBuiltIn) ?? mics.first)?.uid
    }

    // MARK: 卡住時自動重新連接

    /// 拔插耳機、切換輸出裝置時，系統可能中斷送進來的聲音。
    /// 偵測到一段時間沒收到聲音，就拆掉重建錄音連線，接著寫進同一個檔案。
    private func checkStall() {
        guard let file, let recordingSource else { return }
        let now = Date()
        if let t = engine?.lastAudioAt { lastAudioSeen = t }
        let lastAlive = engine.map { $0.lastAudioAt ?? $0.startedAt } ?? .distantPast
        guard now.timeIntervalSince(lastAlive) > Self.stallSeconds,
              now.timeIntervalSince(lastReconnectAttempt) > Self.stallSeconds else { return }
        lastReconnectAttempt = now

        // 從最後一次收到聲音（或開始錄音）到現在的空白，重新連上後補成靜音
        let gap = now.timeIntervalSince(lastAudioSeen ?? startedAt ?? now)
        Log.info(String(format: "stall: no audio for %.1fs (engine %@), reconnecting | ", now.timeIntervalSince(lastAlive),
                        engine?.lastAudioAt == nil ? "never delivered" : "stopped delivering") + DeviceLog.snapshot())
        engine?.stop()
        engine = nil
        appLevel = 0; micLevel = 0

        do {
            // App 的程序可能變了，重新找一次；麥克風不見了就改用內建
            let source = recordingSource.isSystem ? recordingSource
                : (listAudioSources().first { $0.key == recordingSource.key } ?? recordingSource)
            let mic = micUIDInUse.flatMap(Self.availableMic)
            let newEngine = try CaptureEngine(source: source, micUID: mic)
            guard newEngine.sampleRate == file.meta.sampleRate else {
                Log.info("reconnect: sample rate changed \(file.meta.sampleRate) -> \(newEngine.sampleRate)")
                stop(.failure("音訊裝置的取樣率改變，錄音無法接續，已先把錄到的部分存檔。"))
                return
            }
            // 中斷的這段補上靜音，讓錄音檔的時間軸跟實際時間對得上
            if gap > 0 { file.appendSilence(seconds: gap) }
            try connect(newEngine, to: file)
            micUIDInUse = mic
            reconnectCount += 1
            message = "錄音中聲音一度中斷，已自動重新連接（第 \(reconnectCount) 次）。"
            Log.info("reconnected (#\(reconnectCount)) mic=\(mic ?? "off") gapFilled=\(String(format: "%.1f", gap))s")
        } catch {
            message = "錄音中聲音中斷，正在重新連接…"
            Log.info("reconnect failed: \(error)")
        }
    }

    func stop(_ reason: StopReason) {
        guard phase == .recording, let file else { return }
        timer?.invalidate(); timer = nil
        if let quitObserver { NSWorkspace.shared.notificationCenter.removeObserver(quitObserver) }
        quitObserver = nil
        engine?.stop()
        file.close()
        self.engine = nil
        self.file = nil
        appLevel = 0; micLevel = 0
        appMuted = false; micMuted = false
        phase = .saving
        Log.info("recording stopped after \(Int(elapsed))s, reconnects=\(reconnectCount)")

        let raw = file.rawURL, meta = file.metaURL
        Task.detached(priority: .userInitiated) {
            let result = Result { try Finalizer.finalize(rawURL: raw, metaURL: meta) }
            await MainActor.run { self.didFinalize(result, reason: reason) }
        }
    }

    private func didFinalize(_ result: Result<URL, Error>, reason: StopReason) {
        phase = .idle
        switch result {
        case .success(let url):
            lastSaved = url
            let why: String
            switch reason {
            case .limit: why = "已到錄音上限，自動停止。"
            case .sourceQuit: why = "\(recordingSource?.name ?? "App") 已關閉，自動停止。"
            case .failure(let m): why = m
            case .user: why = ""
            }
            message = why.isEmpty ? nil : why
            Notifier.shared.post("錄音已存檔", (why.isEmpty ? "" : why + "\n") + url.lastPathComponent, file: url)
        case .failure(let error):
            message = "存檔失敗：\(error.localizedDescription)。原始錄音保留著，下次開啟 App 時會自動再試一次。"
            Notifier.shared.post("存檔失敗", "原始錄音保留著，下次開啟 App 時會自動再試一次。")
        }
        recordingSource = nil
        refresh()
    }

    private func tick() {
        guard phase == .recording, let startedAt else { return }
        elapsed = Date().timeIntervalSince(startedAt)
        checkStall()
        guard phase == .recording else { return }
        if remaining <= 0 {
            stop(.limit)
        } else if remaining <= 5 * 60, !warnedNearLimit {
            warnedNearLimit = true
            Notifier.shared.post("還有 5 分鐘到錄音上限",
                                 "上限是 \(formatLimit(limitMinutes))。要繼續錄的話，點選單列圖示把上限調高。", sound: true)
        }
    }

    private func watchSourceQuit(_ source: AudioSource) {
        guard let pid = source.pid else { return }
        quitObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier == pid else { return }
            Task { @MainActor in self?.stop(.sourceQuit) }
        }
    }

    private func ensureMicPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// 峰值轉成音量條長度：-50 dB 到 0 dB 對應 0 到 1，下降時緩慢回落，比較好讀。
    private static func meter(_ peak: Float, previous: Float) -> Float {
        let db = 20 * log10(max(peak, 1e-6))
        let target = max(0, min(1, (db + 50) / 50))
        return target >= previous ? target : max(target, previous - 0.08)
    }
}
