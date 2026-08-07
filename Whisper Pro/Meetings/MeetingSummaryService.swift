import Foundation
import LLMkit

@MainActor
final class MeetingSummaryService {
    private let aiService: AIService

    init(aiService: AIService) {
        self.aiService = aiService
    }

    var currentModelName: String {
        aiService.selectedModel(for: aiService.selectedProvider)
    }

    func generateSummary(transcript: [MeetingUtterance], title: String) async throws -> String {
        let rendered = transcript.map { utterance in
            let speaker = utterance.speaker == .me ? "Me" : "Others"
            return "[\(Self.timestamp(utterance.start))] \(speaker): \(utterance.text)"
        }.joined(separator: "\n")

        return try await aiService.completeChat(
            provider: aiService.selectedProvider,
            modelName: currentModelName,
            messages: [.user("Meeting title: \(title)\n\nTranscript:\n\(rendered)")],
            systemPrompt: Self.systemPrompt,
            timeout: 120
        )
    }

    func regenerate(for note: MeetingNote) async throws {
        guard let data = note.segmentsJSON.data(using: .utf8) else {
            throw MeetingSummaryError.invalidTranscript
        }
        let transcript = try JSONDecoder().decode([MeetingUtterance].self, from: data)
        note.status = .summarizing
        do {
            note.summaryMarkdown = try await generateSummary(transcript: transcript, title: note.title)
            note.aiModelName = currentModelName
            note.status = .done
        } catch {
            note.status = .failed
            throw error
        }
    }

    private static func timestamp(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private static let systemPrompt = """
    You are an expert meeting-notes writer. The input is a two-speaker transcript: "Me" is the user and "Others" is everyone else on the call.

    Write structured Markdown in the transcript's language. Start with a one-paragraph overview. Then add "## Topics", with a section for each discussed topic containing its key points, decisions, and timelines when stated. Finish with "## Action items", using Markdown checkboxes and including the owner and deadline only when they were stated.

    Never invent facts, decisions, owners, or deadlines that are not present in the transcript.
    """
}

enum MeetingSummaryError: LocalizedError {
    case invalidTranscript

    var errorDescription: String? { "The saved meeting transcript is invalid." }
}
