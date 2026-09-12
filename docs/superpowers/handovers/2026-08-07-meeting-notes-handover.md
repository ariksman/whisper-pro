# Meeting Notes — handover for the MacBook

Date: 2026-08-07. Spec: `docs/superpowers/specs/2026-08-07-meeting-notes.md`.
Everything below was written on the Linux box **without Xcode — nothing has been compiled**. The first job on the Mac is making both targets build; expect a handful of small compile fixes, not structural ones.

## What was built

**macOS (full version):**
- `Whisper Pro/Meetings/` — backend: `SystemAudioTapRecorder` (Core Audio process tap, macOS 14.4+, mic-only fallback below that or when permission is denied), `MeetingRecordingSession` (two tracks: mic via a dedicated `CoreAudioRecorder` + system audio; 10-min WAV segments; background per-segment transcription; does NOT mute output or pause media, unlike dictation), `MeetingTranscriber` (Groq `verbose_json` timestamps, generic provider fallback; merges tracks into Me/Others utterances), `MeetingNote` (SwiftData, own `meetings.store`), `MeetingSummaryService` (dedicated prompt via `completeChat`, 120 s timeout).
- `Whisper Pro/Views/Meetings/` — Meetings sidebar screen (list + detail, markdown notes, collapsible transcript, regenerate/retry/copy/delete), menu bar item, `ShortcutAction.toggleMeetingRecording` (no default binding — assign in Settings).
- Meeting audio is excluded from the 7-day cleanup; it is deleted right after successful transcription, kept for retry on failure.

**iOS (mic-only version):**
- `Whisper Pro iOS/Meetings/` — `IOSMeetingRecorder` (AVAudioEngine → 16 kHz mono Int16 WAV segments, survives screen lock via `UIBackgroundModes: audio`), `IOSMeetingSession`, `GroqMeetingClient` (Groq does both transcription and summary; key stored as `SharedKeychain.groqKey`).
- `Whisper Pro iOS/Meetings/Views/` — TabView root (Meetings + Setup), list with pinned record control, detail with share sheet; SetupView gained a Groq key field.
- `MeetingNote.swift` is shared into the iOS target via a SOURCE_ROOT reference in pbxproj (SonioxRealtimeClient precedent).

**CloudKit sync:**
- Both apps try `cloudKitDatabase: .private("iCloud.com.prakashjoshipax.WhisperPro")` for the meetings store and fall back to the local store if container creation throws. Existing store URL is reused, so data survives mode switches.
- New `Whisper Pro/WhisperPro+CloudKit.entitlements` used ONLY by `make signed`; `make local` still uses the old entitlements (iCloud entitlements on an ad-hoc build would get the app killed by AMFI at launch — this is why the split exists; don't merge them).
- `make signed` now builds with automatic provisioned signing (`-allowProvisioningUpdates`) and **requires `DEV_TEAM`** in your untracked Makefile override; it errors loudly if missing.
- No push entitlement (`aps-environment`) on purpose: SwiftData+CloudKit syncs on launch/save without it, and the entitlement would break Development-profile signing.

## Steps on the Mac, in order

1. `git pull`, then `make local`. Fix whatever the compiler complains about (most likely suspects: Core Audio process-tap signatures in `SystemAudioTapRecorder.swift`, `CATapDescription(stereoGlobalTapButExcludeProcesses:)`, aggregate-device tap dictionary keys, and SwiftUI details in the new views).
2. Run it. Verify **dictation still works unchanged** (CoreAudioRecorder got an internal NSLock + `rotateOutputFile` — the hot path is shared).
3. Meetings smoke test per spec §Verifikace: record a real call (Meet in a browser + your own voice), check the Me/Others dialogue and generated notes; one meeting >15 min to exercise segment rotation; dictate while a meeting records.
4. macOS will prompt for **Audio Capture** permission on first system-audio recording (new `NSAudioCaptureUsageDescription`). Below macOS 14.4 or if denied → mic-only with a visible warning; that's intended.
5. Set `DEV_TEAM := <your team id>` in the untracked Makefile override, then `make signed`. First run with `-allowProvisioningUpdates` should register the iCloud container `iCloud.com.prakashjoshipax.WhisperPro`; if signing fails, add the iCloud/CloudKit capability to the App ID once in Xcode (Signing & Capabilities) and retry. Console log line tells you which mode won: "CloudKit private database sync" vs "local-only mode".
6. Build "Whisper Pro iOS" on the iPhone. Enter the Groq key in Setup. Record a 5-min voice note with the screen locked; transcript + notes should arrive. Known gap: post-processing (transcription/summary after Stop) does not survive backgrounding — keep the app open until notes are ready (the UI says so).
7. Sync test: signed Mac build + iPhone build, same iCloud account → a finished meeting recorded on one device appears on the other (sync fires on launch/save; give it a minute).

## Known limitations (v1, by design)

- Manual start/stop only; auto call detection and live transcript are phase 2 (spec).
- Speaker split is Me/Others via the two tracks; no diarization. On iOS everything is "Me".
- Segment timestamps only from Groq/OpenAI-compatible providers; others fall back to one block per 10-min chunk.
- Summary uses the currently selected AI provider on macOS (needs its key configured); Groq only on iOS.
- CloudKit sync covers finished notes; there's no conflict UI (last write wins per SwiftData/CloudKit defaults).

## If something needs fixing

Backend design decisions and their reasons are in the spec; the risky/unverified spots were flagged per file in the implementation reports. The single most likely compile-fix area is `SystemAudioTapRecorder.swift` — if the process-tap API fight gets long, plan B (spec §Rizika 1) is ScreenCaptureKit `SCStream` with `capturesAudio`, which reuses the already-granted Screen Recording permission.
