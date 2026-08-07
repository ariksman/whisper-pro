import Foundation
import SwiftData

enum MeetingSpeaker: String, Codable, Sendable {
    case me
    case others
}

struct MeetingUtterance: Codable, Equatable, Sendable {
    let speaker: MeetingSpeaker
    var start: TimeInterval
    var end: TimeInterval
    var text: String
}

enum MeetingStatus: String, Codable, Sendable {
    case recording
    case transcribing
    case summarizing
    case done
    case failed
}

@Model
final class MeetingNote {
    var id: UUID = UUID()
    var title: String = ""
    var createdAt: Date = Date()
    var duration: TimeInterval = 0
    var appName: String?
    var appBundleId: String?
    var segmentsJSON: String = "[]"
    var summaryMarkdown: String?
    var statusRaw: String = MeetingStatus.recording.rawValue
    var audioDirectoryPath: String?
    var transcriptionModelName: String?
    var aiModelName: String?

    var status: MeetingStatus {
        get { MeetingStatus(rawValue: statusRaw) ?? .failed }
        set { statusRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        duration: TimeInterval = 0,
        appName: String? = nil,
        appBundleId: String? = nil,
        segmentsJSON: String = "[]",
        summaryMarkdown: String? = nil,
        status: MeetingStatus = .recording,
        audioDirectoryPath: String? = nil,
        transcriptionModelName: String? = nil,
        aiModelName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.appName = appName
        self.appBundleId = appBundleId
        self.segmentsJSON = segmentsJSON
        self.summaryMarkdown = summaryMarkdown
        self.statusRaw = status.rawValue
        self.audioDirectoryPath = audioDirectoryPath
        self.transcriptionModelName = transcriptionModelName
        self.aiModelName = aiModelName
    }
}
