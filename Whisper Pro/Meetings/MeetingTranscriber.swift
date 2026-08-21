import Foundation

struct MeetingTranscriber {
    private let modelManager: TranscriptionModelManager
    private let serviceRegistry: TranscriptionServiceRegistry

    @MainActor
    init(modelManager: TranscriptionModelManager, serviceRegistry: TranscriptionServiceRegistry) {
        self.modelManager = modelManager
        self.serviceRegistry = serviceRegistry
    }

    @MainActor
    var currentModelName: String? { modelManager.currentTranscriptionModel?.name }

    @MainActor
    func transcribe(
        audioURL: URL,
        speaker: MeetingSpeaker,
        segmentIndex: Int,
        segmentDuration: TimeInterval
    ) async throws -> [MeetingUtterance] {
        guard let model = modelManager.currentTranscriptionModel else {
            throw MeetingTranscriberError.noTranscriptionModel
        }

        let offset = TimeInterval(segmentIndex) * MeetingRecordingSession.segmentDuration
        if model.provider == .groq,
           let key = APIKeyManager.shared.getAPIKey(forProvider: "Groq"),
           !key.isEmpty {
            let segments = try await transcribeVerboseJSON(
                audioURL: audioURL,
                modelName: model.name,
                apiKey: key
            )
            return segments.compactMap { segment in
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return MeetingUtterance(
                    speaker: speaker,
                    start: offset + segment.start,
                    end: offset + (segment.end > segment.start ? segment.end : segmentDuration),
                    text: text
                )
            }
        }

        let text = try await serviceRegistry.transcribe(audioURL: audioURL, model: model)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return [MeetingUtterance(
            speaker: speaker,
            start: offset,
            end: offset + segmentDuration,
            text: text
        )]
    }

    static func merge(_ utterances: [MeetingUtterance]) -> [MeetingUtterance] {
        let sorted = utterances.sorted {
            if $0.start == $1.start { return $0.end < $1.end }
            return $0.start < $1.start
        }
        var result: [MeetingUtterance] = []
        for utterance in sorted {
            if var previous = result.last,
               previous.speaker == utterance.speaker,
               utterance.start - previous.end <= 1 {
                previous.end = max(previous.end, utterance.end)
                previous.text += " " + utterance.text
                result[result.count - 1] = previous
            } else {
                result.append(utterance)
            }
        }
        return result
    }

    private func transcribeVerboseJSON(audioURL: URL, modelName: String, apiKey: String) async throws -> [VerboseSegment] {
        let endpoint = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!
        let boundary = "MeetingBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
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
        field("model", modelName)
        field("response_format", "verbose_json")
        field("temperature", "0")
        // Language: auto by default so a meeting can flow between Finnish and English
        // (or any mix) without being pinned. A concrete "SelectedLanguage" is honored,
        // but the dictation prompt ("TranscriptionPrompt") is deliberately NOT sent:
        // Whisper's prompt conditions language detection, and a dictation sample in one
        // language would bias an entire meeting segment toward that language.
        let language = UserDefaults.standard.string(forKey: "SelectedLanguage") ?? "auto"
        if language != "auto", !language.isEmpty { field("language", language) }
        append("--\(boundary)--\(crlf)")

        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        guard let response = response as? HTTPURLResponse else {
            throw MeetingTranscriberError.invalidResponse
        }
        guard (200...299).contains(response.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "No response body"
            throw MeetingTranscriberError.requestFailed(statusCode: response.statusCode, message: message)
        }
        let decoded = try JSONDecoder().decode(VerboseResponse.self, from: data)
        if let segments = decoded.segments, !segments.isEmpty { return segments }
        let text = decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? [] : [VerboseSegment(start: 0, end: 0, text: text)]
    }

    private struct VerboseResponse: Decodable {
        let text: String
        let segments: [VerboseSegment]?
    }

    private struct VerboseSegment: Decodable {
        let start: TimeInterval
        let end: TimeInterval
        let text: String
    }
}

enum MeetingTranscriberError: LocalizedError {
    case noTranscriptionModel
    case invalidResponse
    case requestFailed(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .noTranscriptionModel:
            return "No transcription model is selected."
        case .invalidResponse:
            return "The transcription provider returned an invalid response."
        case let .requestFailed(statusCode, message):
            return "Transcription request failed (HTTP \(statusCode)): \(message)"
        }
    }
}
