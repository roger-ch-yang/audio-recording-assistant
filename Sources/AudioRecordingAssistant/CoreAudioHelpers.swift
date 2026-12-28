import AppKit
import CoreAudio
import Foundation

struct CoreAudioError: LocalizedError {
    let status: OSStatus
    let what: String
    var errorDescription: String? { "\(what)失敗（錯誤碼 \(status)）" }
}

func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw CoreAudioError(status: status, what: what) }
}

/// 對 Core Audio 屬性存取的薄包裝。
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func array<T>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         of _: T.Type) -> [T] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, raw) == noErr else { return [] }
        let n = Int(size) / MemoryLayout<T>.stride
        return Array(UnsafeBufferPointer(start: raw.bindMemory(to: T.self, capacity: n), count: n))
    }

    static func value<T>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         default initial: T) -> T? {
        var addr = address(selector, scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func string(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    /// 某個裝置在指定方向上的通道數（例如麥克風有幾個輸入通道）。
    static func channelCount(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pidValue = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let st = AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<pid_t>.size), &pidValue, &size, &obj)
        return (st == noErr && obj != kAudioObjectUnknown) ? obj : nil
    }
}

// MARK: - 「是誰的子程序」

/// Chrome、Teams 這類 App 的聲音其實是由「小幫手程序」播出的。
/// macOS 會記錄每個程序是替哪個 App 工作（responsible process），用它把小幫手歸回原本的 App。
private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
private let responsibleFn: ResponsibleFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(sym, to: ResponsibleFn.self)
}()

func responsiblePID(_ pid: pid_t) -> pid_t {
    guard let fn = responsibleFn else { return pid }
    let r = fn(pid)
    return r > 0 ? r : pid
}

// MARK: - 音訊來源（App）

struct AudioProcessInfo {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isPlaying: Bool
}

func listAudioProcesses() -> [AudioProcessInfo] {
    CA.array(CA.system, kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self).compactMap { obj in
        guard let pid = CA.value(obj, kAudioProcessPropertyPID, default: pid_t(0)), pid > 0 else { return nil }
        let playing = CA.value(obj, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0
        return AudioProcessInfo(objectID: obj, pid: pid,
                                bundleID: CA.string(obj, kAudioProcessPropertyBundleID),
                                isPlaying: playing != 0)
    }
}

struct AudioSource: Identifiable, Hashable {
    static let systemKey = "system"

    /// 用來記住選擇：系統聲音是 "system"，App 用 bundle ID。
    let key: String
    let name: String
    let pid: pid_t?               // nil 代表「全部系統聲音」
    /// 這個 App 和它所有小幫手程序的 bundle ID，交給 macOS 依 bundle ID 錄音。
    let bundleIDs: [String]
    let processObjects: [AudioObjectID]
    let isPlaying: Bool

    var id: String { key }
    var isSystem: Bool { key == Self.systemKey }
    var icon: NSImage? {
        guard let pid else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.icon
    }

    static let system = AudioSource(key: systemKey, name: "全部系統聲音", pid: nil,
                                    bundleIDs: [], processObjects: [], isPlaying: false)
}

/// 列出所有曾經接上音訊系統的 App，把小幫手程序合併到主 App 底下。
func listAudioSources() -> [AudioSource] {
    let me = getpid()
    var groups: [pid_t: [AudioProcessInfo]] = [:]
    for p in listAudioProcesses() {
        let owner = responsiblePID(p.pid)
        if owner == me || p.pid == me { continue }
        groups[owner, default: []].append(p)
    }
    var result: [AudioSource] = []
    for (owner, procs) in groups {
        guard let app = NSRunningApplication(processIdentifier: owner),
              app.activationPolicy != .prohibited,
              let bundleID = app.bundleIdentifier else { continue }
        var ids = Set(procs.compactMap(\.bundleID))
        ids.insert(bundleID)
        result.append(AudioSource(key: bundleID,
                                  name: app.localizedName ?? bundleID,
                                  pid: owner,
                                  bundleIDs: ids.sorted(),
                                  processObjects: procs.map(\.objectID),
                                  isPlaying: procs.contains(where: \.isPlaying)))
    }
    // 正在播放的排前面，其餘照名稱
    result.sort { a, b in
        if a.isPlaying != b.isPlaying { return a.isPlaying }
        return a.name.localizedCompare(b.name) == .orderedAscending
    }
    return [.system] + result
}

// MARK: - 麥克風

struct InputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let isBuiltIn: Bool
}

func listInputDevices() -> [InputDevice] {
    CA.array(CA.system, kAudioHardwarePropertyDevices, of: AudioDeviceID.self).compactMap { dev in
        guard CA.channelCount(dev, kAudioObjectPropertyScopeInput) > 0,
              let uid = CA.string(dev, kAudioDevicePropertyDeviceUID),
              let name = CA.string(dev, kAudioObjectPropertyName) else { return nil }
        let transport = CA.value(dev, kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0
        if transport == kAudioDeviceTransportTypeAggregate { return nil }
        return InputDevice(id: dev, uid: uid, name: name, isBuiltIn: transport == kAudioDeviceTransportTypeBuiltIn)
    }
}

// MARK: - 裝置變化紀錄（除錯用）

/// 把「插拔耳機、切換預設輸出／輸入」這類事件寫進 log，錄音出問題時才查得到當時發生什麼事。
enum DeviceLog {
    private static var installed = false
    private static let queue = DispatchQueue(label: "audio-recording-assistant.devicelog")
    private static var last = ""

    static func watch() {
        guard !installed else { return }
        installed = true
        let events: [(AudioObjectPropertySelector, String)] = [
            (kAudioHardwarePropertyDefaultOutputDevice, "default output changed"),
            (kAudioHardwarePropertyDefaultInputDevice, "default input changed"),
            (kAudioHardwarePropertyDevices, "device list changed"),
        ]
        for (selector, label) in events {
            var addr = CA.address(selector)
            AudioObjectAddPropertyListenerBlock(CA.system, &addr, queue) { _, _ in
                let now = snapshot()
                // 本 App 自己建立／拆掉錄音用的組合裝置也會觸發「裝置清單改變」，內容沒變就不記
                guard now != last else { return }
                last = now
                Log.info("\(label) | \(now)")
            }
        }
    }

    /// 目前的預設輸出、預設輸入與所有裝置名稱。
    static func snapshot() -> String {
        func name(_ id: AudioObjectID?) -> String {
            guard let id, id != kAudioObjectUnknown else { return "-" }
            return CA.string(id, kAudioObjectPropertyName) ?? "#\(id)"
        }
        let out = CA.value(CA.system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0))
        let inp = CA.value(CA.system, kAudioHardwarePropertyDefaultInputDevice, default: AudioObjectID(0))
        let all = CA.array(CA.system, kAudioHardwarePropertyDevices, of: AudioDeviceID.self)
            .filter { !(CA.string($0, kAudioDevicePropertyDeviceUID) ?? "").hasPrefix("audio-recording-assistant-") }
            .map { name($0) }
        return "out=\(name(out)) in=\(name(inp)) devices=\(all)"
    }
}
