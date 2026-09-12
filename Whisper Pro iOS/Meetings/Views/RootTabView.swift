import SwiftUI

/// The container app's root: meeting notes, and the setup screen the keyboard and
/// the meeting transcription both depend on.
struct RootTabView: View {
    private enum Tab: Hashable {
        case meetings
        case setup
    }

    // A fresh install has nothing configured, so it opens on Setup; afterwards the
    // app opens on what it is actually for.
    @State private var selection: Tab = SharedKeychain.get(forKey: SharedKeychain.sonioxKey) == nil
        ? .setup
        : .meetings
    @State private var hasGroqKey = SharedKeychain.get(forKey: SharedKeychain.groqKey) != nil

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $selection) {
            MeetingsListView(
                hasGroqKey: hasGroqKey,
                onOpenSetup: { selection = .setup }
            )
            .tabItem {
                Label("Meetings", systemImage: "person.2.wave.2")
            }
            .tag(Tab.meetings)

            SetupView()
                .tabItem {
                    Label("Setup", systemImage: "gearshape")
                }
                .tag(Tab.setup)
        }
        // The keychain isn't observable, so the answer is re-read at the two moments
        // it can have changed behind the app's back: coming back from Setup, and
        // coming back to the foreground (the key may have been added on the Mac).
        .onChange(of: selection) { _, _ in refreshKeyState() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshKeyState() }
        }
    }

    private func refreshKeyState() {
        hasGroqKey = SharedKeychain.get(forKey: SharedKeychain.groqKey) != nil
    }
}
