// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AudioRecordingAssistant",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "AudioRecordingAssistant",
            path: "Sources/AudioRecordingAssistant"
        )
    ]
)
