import AVFoundation
import Foundation

/// 錄音中的檔案策略：
/// - 錄音時把未壓縮的聲音「邊錄邊寫」進暫存檔（App 當掉、電腦沒電，已寫入的部分都還在）
/// - 按停止後才壓成 .m4a 放進錄音資料夾，成功後刪掉暫存檔
/// - 下次開啟 App 時，若發現沒處理完的暫存檔，自動補壓成「（復原）」檔
///
/// 為什麼不直接邊錄邊寫 .m4a：.m4a 要在錄完時寫入目錄資訊，中途斷掉整個檔案會打不開。
enum Storage {
    static var recordingsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Recordings", isDirectory: true)
    }
    static var inProgressFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Audio Recording Assistant/in-progress", isDirectory: true)
    }
}

struct RecordingMeta: Codable {
    var sampleRate: Double
    var sourceName: String
    var startedAt: Date
}

final class RawRecording {
    let rawURL: URL
    let metaURL: URL
    let meta: RecordingMeta
    private let handle: FileHandle
    private let lock = NSLock()

    init(sampleRate: Double, sourceName: String, startedAt: Date) throws {
        let dir = Storage.inProgressFolder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID().uuidString
        rawURL = dir.appendingPathComponent(id + ".pcm")
        metaURL = dir.appendingPathComponent(id + ".json")
        meta = RecordingMeta(sampleRate: sampleRate, sourceName: sourceName, startedAt: startedAt)
        try JSONEncoder().encode(meta).write(to: metaURL)
        FileManager.default.createFile(atPath: rawURL.path, contents: nil)
        handle = try FileHandle(forWritingTo: rawURL)
    }

    func append(_ bytes: UnsafeRawBufferPointer) {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        handle.write(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none))
    }

    /// 寫入一段靜音（16-bit 立體聲的 0），用來補錄音中斷的空白。
    func appendSilence(seconds: TimeInterval) {
        let frames = Int(seconds * meta.sampleRate)
        guard frames > 0 else { return }
        let chunk = Data(count: min(frames, Int(meta.sampleRate)) * 4)   // 每次最多一秒
        lock.lock(); defer { lock.unlock() }
        var left = frames * 4
        while left > 0 {
            let n = min(left, chunk.count)
            handle.write(chunk.prefix(n))
            left -= n
        }
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        try? handle.synchronize()
        try? handle.close()
    }
}

enum Finalizer {
    static let bitRate = 96_000   // 約 43 MB／小時，人聲清楚

    /// 把暫存檔壓成 .m4a，回傳最後的檔案位置。成功才刪暫存檔。
    static func finalize(rawURL: URL, metaURL: URL, recovered: Bool = false) throws -> URL {
        let meta = try JSONDecoder().decode(RecordingMeta.self, from: Data(contentsOf: metaURL))
        try FileManager.default.createDirectory(at: Storage.recordingsFolder, withIntermediateDirectories: true)
        let out = uniqueURL(base: fileName(meta: meta) + (recovered ? "（復原）" : ""))
        try encode(rawURL: rawURL, sampleRate: meta.sampleRate, to: out)
        try? FileManager.default.removeItem(at: rawURL)
        try? FileManager.default.removeItem(at: metaURL)
        return out
    }

    /// 找出上次沒處理完的暫存檔並補存。
    static func recoverLeftovers() -> [URL] {
        let dir = Storage.inProgressFolder
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var saved: [URL] = []
        for raw in files where raw.pathExtension == "pcm" {
            let meta = raw.deletingPathExtension().appendingPathExtension("json")
            let size = (try? raw.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard FileManager.default.fileExists(atPath: meta.path), size > 0 else {
                try? FileManager.default.removeItem(at: raw); try? FileManager.default.removeItem(at: meta); continue
            }
            do {
                saved.append(try finalize(rawURL: raw, metaURL: meta, recovered: true))
                Log.info("recovered \(raw.lastPathComponent)")
            } catch {
                Log.info("recover failed \(raw.lastPathComponent): \(error)")
            }
        }
        return saved
    }

    static func fileName(meta: RecordingMeta) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH-mm"
        let source = meta.sourceName.replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression)
        return "\(f.string(from: meta.startedAt)) \(source)"
    }

    private static func uniqueURL(base: String) -> URL {
        let dir = Storage.recordingsFolder
        var url = dir.appendingPathComponent(base + ".m4a")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).m4a"); n += 1
        }
        return url
    }

    private static func encode(rawURL: URL, sampleRate: Double, to out: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: bitRate,
        ]
        let reader = try FileHandle(forReadingFrom: rawURL)
        defer { try? reader.close() }
        let file = try AVAudioFile(forWriting: out, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunkFrames = AVAudioFrameCount(sampleRate)   // 每次處理一秒
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkFrames),
              let ch = buffer.floatChannelData else { throw CoreAudioError(status: -1, what: "準備存檔") }
        let bytesPerFrame = 2 * MemoryLayout<Int16>.size
        while true {
            let data = try reader.read(upToCount: Int(chunkFrames) * bytesPerFrame) ?? Data()
            let frames = data.count / bytesPerFrame
            if frames == 0 { break }
            data.withUnsafeBytes { raw in
                let s = raw.bindMemory(to: Int16.self)
                for i in 0..<frames {
                    ch[0][i] = Float(s[i * 2]) / 32767
                    ch[1][i] = Float(s[i * 2 + 1]) / 32767
                }
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            try file.write(from: buffer)
        }
        file.close()
    }
}
