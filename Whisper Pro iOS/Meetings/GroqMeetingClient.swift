import Foundation

struct GroqMeetingClient: IOSMeetingClient {
    static let summaryModelDefaultsKey = "MeetingSummaryModelIOS"
    static let transcriptionModelDefaultsKey = "MeetingTranscriptionModelIOS"
    static let defaultSummaryModel = "openai/gpt-oss-120b"
    static let defaultTranscriptionModel = "whisper-large-v3-turbo"

    struct TranscriptionSegment: Decodable, Sendable {
        let start: TimeInterval
        let end: TimeInterval
        let text: String
    }

    enum ClientError: LocalizedError {
        case missingAPIKey
        case invalidResponse
        case requestFailed(statusCode: Int, message: String)
        case emptyCompletion

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return "A Groq API key is required for meeting transcription and notes."
            case .invalidResponse:
                return "Groq returned an invalid response."
            case let .requestFailed(statusCode, message):
                return "Groq request failed (HTTP \(statusCode)): \(message)"
            case .emptyCompletion:
                return "Groq returned an empty meeting summary."
            }
        }
    }

    var transcriptionModel: String {
        UserDefaults.standard.string(forKey: Self.transcriptionModelDefaultsKey) ?? Self.defaultTranscriptionModel
    }

    var summaryModel: String {
        UserDefaults.standard.string(forKey: Self.summaryModelDefaultsKey) ?? Self.defaultSummaryModel
    }

    func transcribe(audioURL: URL) async throws -> [TranscriptionSegment] {
        let apiKey = try requiredAPIKey()
        let boundary = "MeetingBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let audioData = try Data(contentsOf: audioURL)
        var body = Data()
        let crlf = "\r\n"
        func append(_ value: String) { body.append(Data(value.utf8)) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\(crlf)")
            append("Content-Disposition: form-data; name=\"\(name)\"\(crlf)\(crlf)")
            append("\(value)\(crlf)")
        }
        append("--\(boundary)\(crlf)")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(audioURL.lastPathComponent)\"\(crlf)")
        append("Content-Type: audio/wav\(crlf)\(crlf)")
        body.append(audioData)
        append(crlf)
        field("model", transcriptionModel)
        field("response_format", "verbose_json")
        field("temperature", "0")
        let language = UserDefaults.standard.string(forKey: "SelectedLanguage") ?? "auto"
        if language != "auto", !language.isEmpty { field("language", language) }
        append("--\(boundary)--\(crlf)")

        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        try validate(response: response, data: data)
        let decoded = try JSONDecoder().decode(VerboseResponse.self, from: data)
        if let segments = decoded.segments, !segments.isEmpty { return segments }
        let text = decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? [] : [TranscriptionSegment(start: 0, end: 0, text: text)]
    }

    func generateSummary(transcript: [MeetingUtterance], title: String) async throws -> String {
        let rendered = transcript.map { utterance in
            "[\(Self.timestamp(utterance.start))] Me: \(utterance.text)"
        }.joined(separator: "\n")
        let payload = ChatRequest(
            model: summaryModel,
            messages: [
                .init(role: "system", content: Self.systemPrompt),
                .init(role: "user", content: "Meeting title: \(title)\n\nTranscript:\n\(rendered)")
            ]
        )
        var request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("Bearer \(try requiredAPIKey())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response: response, data: data)
        let content = try JSONDecoder().decode(ChatResponse.self, from: data)
            .choices.first?.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let content, !content.isEmpty else { throw ClientError.emptyCompletion }
        return content
    }

    private func requiredAPIKey() throws -> String {
        guard let key = SharedKeychain.get(forKey: SharedKeychain.groqKey), !key.isEmpty else {
            throw ClientError.missingAPIKey
        }
        return key
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let response = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        guard (200...299).contains(response.statusCode) else {
            throw ClientError.requestFailed(
                statusCode: response.statusCode,
                message: String(data: data, encoding: .utf8) ?? "No response body"
            )
        }
    }

    private static func timestamp(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private struct VerboseResponse: Decodable {
        let text: String
        let segments: [TranscriptionSegment]?
    }

    private struct ChatRequest: Encodable {
        let model: String
        let messages: [Message]
        struct Message: Codable { let role: String; let content: String }
    }

    private struct ChatResponse: Decodable {
        let choices: [Choice]
        struct Choice: Decodable { let message: Message }
        struct Message: Decodable { let content: String }
    }

    // Intentionally identical to MeetingSummaryService.systemPrompt on macOS.
    private static let systemPrompt = """
    You are an expert meeting-notes writer. The input is a two-speaker transcript: "Me" is the user and "Others" is everyone else on the call.

    Write structured Markdown in the transcript's language. Start with a one-paragraph overview. Then add "## Topics", with a section for each discussed topic containing its key points, decisions, and timelines when stated. Finish with "## Action items", using Markdown checkboxes and including the owner and deadline only when they were stated.

    Never invent facts, decisions, owners, or deadlines that are not present in the transcript.
    """
}
