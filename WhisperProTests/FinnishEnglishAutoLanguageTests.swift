import Testing
import Foundation
@testable import WhisperPro

/// Regression cover for seamless Finnish/English dictation: "auto" must never leak a
/// language-biasing prompt into local Whisper, Finnish must be a first-class language
/// everywhere English is, and meeting transcript merging must keep short utterances
/// from adjacent tracks in order.
struct FinnishEnglishAutoLanguageTests {

    // MARK: - WhisperPrompt: auto produces an empty prompt

    /// A prompt written in one language biases whisper_full's language detection toward
    /// that language. With SelectedLanguage = auto (Antti's default) the prompt sent to
    /// Whisper MUST be empty so detection stays free.
    @Test @MainActor func autoSelectedLanguageYieldsEmptyTranscriptionPrompt() {
        UserDefaults.standard.set("auto", forKey: "SelectedLanguage")
        let prompt = WhisperPrompt()
        prompt.updateTranscriptionPrompt()
        #expect(prompt.transcriptionPrompt == "")
        #expect(UserDefaults.standard.string(forKey: "TranscriptionPrompt") == "")
    }

    /// Same contract when the key is unset entirely (nil behaves as auto).
    @Test @MainActor func unsetSelectedLanguageYieldsEmptyTranscriptionPrompt() {
        UserDefaults.standard.removeObject(forKey: "SelectedLanguage")
        let prompt = WhisperPrompt()
        prompt.updateTranscriptionPrompt()
        #expect(prompt.transcriptionPrompt == "")
    }

    // MARK: - WhisperPrompt: Finnish has a real priming sample

    @Test @MainActor func finnishHasNativePromptSample() {
        let prompt = WhisperPrompt()
        let sample = prompt.getLanguagePrompt(for: "fi")
        #expect(!sample.isEmpty)
        // Must be actual Finnish, not an English fallback wearing a fi label.
        #expect(sample != prompt.getLanguagePrompt(for: "en"))
    }

    /// A concretely pinned language still gets its priming sample (only auto is empty).
    @Test @MainActor func pinnedFinnishKeepsItsPrompt() {
        UserDefaults.standard.set("fi", forKey: "SelectedLanguage")
        let prompt = WhisperPrompt()
        prompt.updateTranscriptionPrompt()
        #expect(prompt.transcriptionPrompt == prompt.getLanguagePrompt(for: "fi"))
        #expect(!prompt.transcriptionPrompt.isEmpty)
    }

    /// Custom per-language prompts win over the built-in table, including Finnish.
    @Test @MainActor func customPromptOverridesBuiltInFinnish() {
        let prompt = WhisperPrompt()
        defer { prompt.setCustomPrompt("", for: "fi") }
        prompt.setCustomPrompt("Suomi-testi", for: "fi")
        UserDefaults.standard.set("fi", forKey: "SelectedLanguage")
        prompt.updateTranscriptionPrompt()
        #expect(prompt.transcriptionPrompt == "Suomi-testi")
    }

    // MARK: - Language support tables

    /// Finnish must be a valid, selectable language for multilingual models (the
    /// Settings chips feed Soniox's strict auto hints; a missing entry means Finnish
    /// can't be hinted at all).
    @Test func finnishResolvesAcrossProviderDictionaries() {
        #expect(LanguageDictionary.all["fi"] != nil)
        let groqLanguages = LanguageDictionary.forProvider(isMultilingual: true, provider: .groq)
        #expect(groqLanguages["fi"] != nil)
        let sonioxLanguages = LanguageDictionary.forProvider(isMultilingual: true, provider: .soniox)
        #expect(sonioxLanguages["fi"] != nil)
    }

    // MARK: - Soniox auto hints with Finnish

    private func general(in payload: [String: Any]) -> [[String: String]]? {
        (payload["context"] as? [String: Any])?["general"] as? [[String: String]]
    }

    private func value(for key: String, in payload: [String: Any]) -> String? {
        general(in: payload)?.first { $0["key"] == key }?["value"]
    }

    /// Finnish first + English second: the first hint is treated as primary so short
    /// ambiguous words resolve to Finnish instead of a lookalike language.
    @Test func autoHintsWithFinnishPrimaryTreatFinnishAsPrimary() {
        let payload = SonioxRealtimeClient.makeConfigPayload(
            apiKey: "k", model: "m", language: "auto",
            customVocabulary: [], preferredHints: ["fi", "en"]
        )
        #expect(payload["language_hints"] as? [String] == ["fi", "en"])
        #expect(payload["language_hints_strict"] as? Bool == true)
        #expect(value(for: "language", in: payload) == "Finnish")
        let instructions = value(for: "instructions", in: payload)
        #expect(instructions?.contains("primarily speaks Finnish") == true)
        #expect(instructions?.contains("English") == true)
    }

    /// Consecutive sessions that switch languages stay inside the hint set — the
    /// strict flag keeps Soniox from wandering to related languages.
    @Test func englishFirstThenFinnishStaysWithinHints() {
        let englishFirst = SonioxRealtimeClient.makeConfigPayload(
            apiKey: "k", model: "m", language: "auto",
            customVocabulary: [], preferredHints: ["en", "fi"]
        )
        #expect(englishFirst["language_hints"] as? [String] == ["en", "fi"])

        // A concrete pin (e.g. user explicitly chose English) outputs only that one.
        let pinned = SonioxRealtimeClient.makeConfigPayload(
            apiKey: "k", model: "m", language: "en",
            customVocabulary: [], preferredHints: ["en", "fi"]
        )
        #expect(pinned["language_hints"] as? [String] == ["en"])
    }

    // MARK: - Meeting transcript merge

    private func utterance(_ speaker: MeetingSpeaker, _ start: TimeInterval, _ end: TimeInterval, _ text: String) -> MeetingUtterance {
        MeetingUtterance(speaker: speaker, start: start, end: end, text: text)
    }

    /// Short utterances from both tracks interleave by absolute time without dropping
    /// or reordering either side.
    @Test func mergeInterleavesShortUtterancesFromBothTracks() {
        let merged = MeetingTranscriber.merge([
            utterance(.others, 10, 12, "Hei"),
            utterance(.me, 0, 2, "Moi"),
            utterance(.me, 3, 4, "kuuletko"),
            utterance(.others, 13, 15, "morjesta"),
        ])
        #expect(merged.map(\.text) == ["Moi", "kuuletko", "Hei", "morjesta"])
        #expect(merged.map(\.speaker) == [.me, .me, .others, .others])
    }

    /// Adjacent same-speaker segments within the 1 s gap fuse into one utterance;
    /// code-switching mid-meeting therefore stays readable per turn.
    @Test func mergeJoinsAdjacentSameSpeakerSegments() {
        let merged = MeetingTranscriber.merge([
            utterance(.me, 100, 105, "That works"),
            utterance(.others, 200, 210, "Selkeä."),
            utterance(.me, 106, 110, "let's go"),
        ])
        // me@100-105 and me@106-110 are within 1s -> joined; others stays separate.
        #expect(merged.count == 2)
        #expect(merged[0].text == "That works let's go")
        #expect(merged[1].text == "Selkeä.")
    }

    /// Empty input and far-apart segments pass through unchanged.
    @Test func mergeHandlesDegenerateInputs() {
        #expect(MeetingTranscriber.merge([]).isEmpty)

        let single = [utterance(.me, 0, 5, "one")]
        #expect(MeetingTranscriber.merge(single) == single)

        let farApart = [
            utterance(.me, 0, 10, "a"),
            utterance(.me, 60 * 10, 60 * 10 + 5, "b"),  // next segment, same speaker
        ]
        #expect(MeetingTranscriber.merge(farApart).count == 2)
    }
}
