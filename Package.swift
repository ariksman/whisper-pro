// swift-tools-version: 5.9
import PackageDescription

// No app host, simulator, packages, keychain, or audio device is needed for these
// deterministic tests. Compile the actual production session, not a model of it.
let package = Package(
    name: "MeetingCoreVerification",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MeetingCoreVerification", path: ".", sources: [
            "Whisper Pro/HeadlessTestLaunchPolicy.swift",
            "Whisper Pro/Shortcuts/RecordingModeStartPolicy.swift",
            "Whisper Pro/Transcription/Engine/DictationStartBoundary.swift",
            "Whisper Pro/Meetings/MeetingNote.swift",
            "Whisper Pro iOS/Meetings/IOSMeetingSession.swift",
            "Whisper Pro iOS/Meetings/MeetingRecorderLifecycle.swift",
            "Whisper Pro iOS/Meetings/MeetingWAVSink.swift",
            "Whisper Pro iOS/Meetings/GroqMeetingClient.swift",
            "Shared iOS/SharedKeychain.swift",
            "Shared iOS/PCM16Converter.swift"
        ]),
        .testTarget(name: "MeetingCoreVerificationTests", dependencies: ["MeetingCoreVerification"],
                    path: "Tests/MeetingCoreVerificationTests")
    ]
)
