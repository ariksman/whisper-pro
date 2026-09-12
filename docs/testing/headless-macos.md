# Headless macOS tests and no-device meeting regressions

`make test` builds a dedicated test host before launching any tests. It does not
construct `WhisperProApp`, its service properties, AppDelegate, WindowGroup,
MenuBarExtra, hotkeys, migrations or startup cleanup jobs. Production builds do
not define `WHISPERPRO_HEADLESS_TESTING` and keep their normal entry point and
CloudKit entitlement policy.

The harness (`scripts/test-headless.py`) requires:

- Debug/ad-hoc signing and a separate `.HeadlessTests` bundle identity;
- `LSBackgroundOnly=true` in the actual product before launch;
- no team/iCloud entitlements in the actual code signature;
- only the `WhisperProTests` target in an audited generated `.xctestrun`;
- a fresh home under the selected DerivedData directory, passed explicitly as
  `HOME`, `CFFIXED_USER_HOME` and `WHISPERPRO_TEST_ROOT` to the host;
- a successful direct `--verify-isolation-only` preflight before XCTest starts.

The test-only entry point checks actual Foundation home/application-support
resolution, then records every URL from the production persistent-store factory.
It uses `.prohibited` activation and no application delegate. The receipt is
`<testHome>/headless-receipt.json`; store URLs must stay under that home.

## Preferences are separate from Foundation home

On macOS, `CFFIXED_USER_HOME` alone does not redirect cfprefsd writes. Even an
absolute suite path ending in `Library/Preferences/<domain>` can be normalized
back into the login user's Preferences directory. The test host therefore uses
an absolute suite at `<testHome>/headless-defaults` (outside that suffix) and
replaces the `standardUserDefaults` class getter in this test process before app
services are constructed. This Objective-C runtime hook is compiled out of
production. Tests verify both UserDefaults and SwiftUI AppStorage writes in the
physical task-local plist, not just an in-memory dictionary.

Keychain is not isolated by HOME either. AI seeding fixtures explicitly construct
AIService with a no-key provider; they do not look up real provider credentials.
Snapshot fixtures use ImageRenderer with inert callbacks, never visible windows,
and write under the test home instead of shared fixed `/tmp` names.

## Commands

- Full macOS unit/snapshot suite: `make test`
- Build and inspect without starting the host:
  `make test TEST_OPTIONS="--build-only"`
- Build plus background-only storage preflight, without XCTest:
  `make test TEST_OPTIONS="--isolation-only"`
- Focus a suite:
  `make test TEST_OPTIONS="--only-testing WhisperProTests/MeetingStoreModePolicyTests"`
- Preserve an explicit result bundle:
  `make test TEST_OPTIONS="--result-bundle /absolute/task/path/tests.xcresult"`

Override `TEST_DERIVED_DATA` and `--packages` for concurrent workers. The harness
uses two build jobs and disables parallel test workers. `make` still performs its
normal dependency setup; use a sandbox build HOME/DEPS_DIR when dependency setup
must not touch a shared directory. `make local` also copies into `$HOME/Downloads`
and removes its previous output: give it a sandbox HOME and a fresh
`LOCAL_DERIVED_DATA` for verification. Never launch that product during a
background-only verification task.

## Deterministic iOS session tests on macOS

`swift test --jobs 2` uses the root verification package. It compiles the actual
iOS meeting session and recorder lifecycle/WAV sink sources on macOS, injecting
only recorder, permission and network boundaries. It does not construct an audio
engine, query the Keychain, boot a simulator, or call a network transcription
provider. Synthetic AVAudioPCMBuffer/AVAudioFile fixtures exercise format
conversion and segmented WAV finalization. These tests do not prove live device
route changes, audio fidelity, permissions, process-tap capture, signed CloudKit
sync, or iPhone background behavior; those remain manual.
