import CoreAudio
import Foundation

/// 用 macOS 內建的「音訊擷取（process tap）」錄下 App 的聲音，
/// 再把麥克風放進同一個私有的「組合裝置」，讓兩路聲音由系統對齊時間後一起送進來，混成一路立體聲。
final class CaptureEngine {
    /// 每次收到一段聲音時呼叫（在背景執行緒）：交出混好的 16-bit 立體聲資料。
    var onAudio: ((UnsafeRawBufferPointer) -> Void)?
    /// 大約每秒 15 次回報音量（0~1 的峰值），在主執行緒呼叫。
    var onLevels: ((Float, Float) -> Void)?

    private(set) var sampleRate: Double = 48_000
    private(set) var startedAt = Date()

    /// 最後一次收到聲音的時間（還沒收到過就是 nil）。用來偵測「錄音卡住、系統不再送聲音進來」。
    var lastAudioAt: Date? {
        heartbeatLock.lock(); defer { heartbeatLock.unlock() }
        return _lastAudioAt
    }
    private let heartbeatLock = NSLock()
    private static let debugStallAfter: TimeInterval? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--debug-stall-after"), i + 1 < a.count else { return nil }
        return TimeInterval(a[i + 1])
    }()
    private var _lastAudioAt: Date?

    /// 靜音：那一路聲音不寫進錄音檔（音量條照樣顯示，耳機裡聽到的也不變）。可從任何執行緒設定。
    var appMuted: Bool {
        get { heartbeatLock.lock(); defer { heartbeatLock.unlock() }; return _appMuted }
        set { heartbeatLock.lock(); _appMuted = newValue; heartbeatLock.unlock() }
    }
    var micMuted: Bool {
        get { heartbeatLock.lock(); defer { heartbeatLock.unlock() }; return _micMuted }
        set { heartbeatLock.lock(); _micMuted = newValue; heartbeatLock.unlock() }
    }
    private var _appMuted = false
    private var _micMuted = false
    /// 實際套用的音量（0~1），在錄音執行緒裡慢慢追上目標，靜音時淡出而不是一刀切，避免「啵」一聲
    private var gainApp: Float = 1
    private var gainMic: Float = 1

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "audio-recording-assistant.capture", qos: .userInteractive)

    private var micStreamCount = 0
    private var scratch: [Int16] = []
    private var peakApp: Float = 0
    private var peakMic: Float = 0
    private var framesSinceLevel = 0
    private var loggedLayout = false

    private var tapDescription: CATapDescription?
    private var ownerPID: pid_t?
    private var tappedProcesses: Set<AudioObjectID> = []
    private var processListener: AudioObjectPropertyListenerBlock?

    init(source: AudioSource, micUID: String?) throws {
        try createTap(source: source)
        try createAggregate(micUID: micUID)
    }

    deinit { stop() }

    // MARK: 建立

    private func createTap(source: AudioSource) throws {
        let desc: CATapDescription
        if source.isSystem {
            // 全部系統聲音：排除自己（本 App 不會發聲，保險起見）
            let me = CA.processObject(for: getpid()).map { [$0] } ?? []
            desc = CATapDescription(stereoGlobalTapButExcludeProcesses: me)
        } else {
            // 依「程序」錄。不用 macOS 26 的 bundle ID 自動追蹤（processRestoreEnabled）：
            // 實測它有時要等 App 開始出聲才啟動，會吃掉開頭一兩秒。新冒出來的小幫手程序改由 watchNewProcesses() 補上。
            let initial = source.processObjects
            desc = CATapDescription(stereoMixdownOfProcesses: initial)
            ownerPID = source.pid
            tappedProcesses = Set(initial)
        }
        desc.name = "Audio Recording Assistant"
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted   // 不影響耳機裡聽到的聲音
        tapDescription = desc

        try check(AudioHardwareCreateProcessTap(desc, &tapID), "建立 App 聲音擷取")
        Log.info("tap created id=\(tapID) system=\(source.isSystem) procs=\(desc.processes)")
    }

    // MARK: 追蹤新的小幫手程序

    /// Teams、Chrome 這類 App 可能在錄音途中才開出負責聲音的小幫手程序（例如進入會議時）。
    /// 監看系統的程序清單，發現同一個 App 的新程序就加進錄音。
    private func watchNewProcesses() {
        guard ownerPID != nil else { return }
        var addr = CA.address(kAudioHardwarePropertyProcessObjectList)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.syncProcesses() }
        if AudioObjectAddPropertyListenerBlock(CA.system, &addr, queue, block) == noErr {
            processListener = block
        }
        syncProcesses()
    }

    private func syncProcesses() {
        guard let ownerPID, let tapDescription, tapID != kAudioObjectUnknown else { return }
        let current = Set(listAudioProcesses().filter { responsiblePID($0.pid) == ownerPID }.map(\.objectID))
        let added = current.subtracting(tappedProcesses)
        guard !added.isEmpty else { return }
        tappedProcesses.formUnion(added)
        tapDescription.processes = Array(tappedProcesses)
        var addr = CA.address(kAudioTapPropertyDescription)
        var ref = Unmanaged.passUnretained(tapDescription)
        let st = AudioObjectSetPropertyData(tapID, &addr, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), &ref)
        Log.info("tap processes += \(added.sorted()) status=\(st)")
    }

    private func createAggregate(micUID: String?) throws {
        guard let tapUID = CA.string(tapID, kAudioTapPropertyUID) else {
            throw CoreAudioError(status: -1, what: "讀取擷取代號")
        }
        var desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Audio Recording Assistant",
            kAudioAggregateDeviceUIDKey: "audio-recording-assistant-" + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            // 不能設 true：那會讓整個裝置等到「被錄的 App 開始出聲」才啟動，
            // 期間連麥克風都收不到；開始錄音時電腦沒在播東西，就會一直錄不到。
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        // 組合裝置需要一個「時鐘」決定錄音的節拍：
        // - 有開麥克風：用麥克風當時鐘，App 聲音跟著它校正，兩路才不會越錄越對不上
        // - 沒開麥克風：用 MacBook 內建喇叭當時鐘（只借它的節拍，不會從喇叭放出任何聲音）。
        //   刻意不用 AirPods：把它拉進來可能會啟動它的麥克風，讓耳機切成通話音質。
        if let clockUID = micUID ?? builtInOutputUID() {
            desc[kAudioAggregateDeviceMainSubDeviceKey] = clockUID
            desc[kAudioAggregateDeviceSubDeviceListKey] = [[
                kAudioSubDeviceUIDKey: clockUID,
                kAudioSubDeviceDriftCompensationKey: false,
            ]]
        }
        try check(AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggregateID), "建立錄音用的組合裝置")

        sampleRate = CA.value(aggregateID, kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
        if sampleRate <= 0 { sampleRate = 48_000 }
        if let micUID, let mic = listInputDevices().first(where: { $0.uid == micUID }) {
            micStreamCount = CA.array(mic.id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput,
                                      of: AudioStreamID.self).count
        }
        Log.info("aggregate id=\(aggregateID) rate=\(sampleRate) micStreams=\(micStreamCount)")
    }

    /// 內建、只有輸出沒有輸入的裝置（MacBook 喇叭）。
    private func builtInOutputUID() -> String? {
        for dev in CA.array(CA.system, kAudioHardwarePropertyDevices, of: AudioDeviceID.self) {
            let transport = CA.value(dev, kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0
            guard transport == kAudioDeviceTransportTypeBuiltIn,
                  CA.channelCount(dev, kAudioObjectPropertyScopeOutput) > 0,
                  CA.channelCount(dev, kAudioObjectPropertyScopeInput) == 0 else { continue }
            return CA.string(dev, kAudioDevicePropertyDeviceUID)
        }
        return nil
    }

    // MARK: 開始／停止

    func start() throws {
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.process(input)
        }, "準備錄音")
        try check(AudioDeviceStart(aggregateID, ioProcID), "開始錄音")
        startedAt = Date()
        queue.async { self.watchNewProcesses() }
    }

    func stop() {
        if let processListener {
            var addr = CA.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(CA.system, &addr, queue, processListener)
            self.processListener = nil
        }
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        queue.sync {}   // 等最後一段聲音處理完
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: 混音

    private func process(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        // 開發用：`--debug-stall-after N` 模擬錄音 N 秒後系統不再送聲音進來，測自動重新連接
        if let n = Self.debugStallAfter, Date().timeIntervalSince(startedAt) > n { return }
        heartbeatLock.lock()
        _lastAudioAt = Date()
        let targetApp: Float = _appMuted ? 0 : 1, targetMic: Float = _micMuted ? 0 : 1
        heartbeatLock.unlock()
        if !loggedLayout {
            loggedLayout = true
            // 第一段聲音直接套用目前的靜音狀態，不要從「有聲」淡出（自動重新連接時會漏出一小段）
            gainApp = targetApp; gainMic = targetMic
            Log.info(String(format: "first audio after %.1fs, layout: ", Date().timeIntervalSince(startedAt)) + buffers.map { "[\($0.mNumberChannels)ch \($0.mDataByteSize)B]" }.joined(separator: " "))
        }

        // 前面幾個 buffer 是麥克風，其後是 App 聲音
        // 每個通道記下（資料, 間隔）：交錯的 buffer 要每隔 ch 個取一個樣本
        var micChannels: [(UnsafeBufferPointer<Float>, Int)] = []
        var appChannels: [(UnsafeBufferPointer<Float>, Int)] = []
        var frames = Int.max
        for (i, b) in buffers.enumerated() {
            guard let data = b.mData, b.mNumberChannels > 0 else { continue }
            let ch = Int(b.mNumberChannels)
            let n = Int(b.mDataByteSize) / MemoryLayout<Float>.size / ch
            frames = min(frames, n)
            let ptr = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: n * ch)
            for c in 0..<ch {
                let slice = (UnsafeBufferPointer(rebasing: ptr[c..<ptr.count]), ch)
                if i < micStreamCount { micChannels.append(slice) } else { appChannels.append(slice) }
            }
        }
        guard frames != Int.max, frames > 0 else { return }

        if scratch.count < frames * 2 { scratch = [Int16](repeating: 0, count: frames * 2) }
        let micGain: Float = micChannels.isEmpty ? 0 : 1 / Float(micChannels.count)
        var pApp = peakApp, pMic = peakMic
        var gApp = gainApp, gMic = gainMic
        let fadeStep = Float(1 / (0.02 * sampleRate))   // 20 毫秒淡入淡出

        for f in 0..<frames {
            var mic: Float = 0
            for (c, s) in micChannels { mic += c[f * s] }
            mic *= micGain
            var l: Float = 0, r: Float = 0
            if appChannels.count >= 2 {
                l = appChannels[0].0[f * appChannels[0].1]; r = appChannels[1].0[f * appChannels[1].1]
            } else if let (only, s) = appChannels.first {
                l = only[f * s]; r = l
            }
            // 音量條看的是靜音前的聲音：靜音時你仍看得到聲音有進來
            pApp = max(pApp, abs(l), abs(r))
            pMic = max(pMic, abs(mic))
            gApp += max(-fadeStep, min(fadeStep, targetApp - gApp))
            gMic += max(-fadeStep, min(fadeStep, targetMic - gMic))
            scratch[f * 2] = toInt16(l * gApp + mic * gMic)
            scratch[f * 2 + 1] = toInt16(r * gApp + mic * gMic)
        }
        peakApp = pApp; peakMic = pMic
        gainApp = gApp; gainMic = gMic

        scratch.withUnsafeBytes { all in
            onAudio?(UnsafeRawBufferPointer(rebasing: all[0..<(frames * 2 * MemoryLayout<Int16>.size)]))
        }

        framesSinceLevel += frames
        if Double(framesSinceLevel) >= sampleRate / 15 {
            let a = peakApp, m = peakMic
            peakApp = 0; peakMic = 0; framesSinceLevel = 0
            DispatchQueue.main.async { [weak self] in self?.onLevels?(a, m) }
        }
    }

    @inline(__always) private func toInt16(_ x: Float) -> Int16 {
        Int16(max(-1, min(1, x)) * 32767)
    }
}
