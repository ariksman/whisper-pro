// Bundle ID used: com.prakashjoshipax.WhisperPro (iOS app target).
import SwiftUI
import SwiftData
import OSLog

@main
struct WhisperProIOSApp: App {
    private let container: ModelContainer
    @StateObject private var meetingSession: IOSMeetingSession

    init() {
        let logger = Logger(subsystem: "com.prakashjoshipax.WhisperPro", category: "Initialization")
        let schema = Schema([MeetingNote.self])
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.prakashjoshipax.WhisperPro", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
            let storeURL = appSupport.appendingPathComponent("meetings.store")
            let meetingStoreMode = MeetingStoreModePolicy.currentMode()
            // The factory builds ONLY the configuration matching the mode it is
            // handed, so a CloudKit ModelConfiguration is never even constructed
            // unless CloudKit is actually being attempted (XCTest/simulator
            // processes stay on the local path end to end).
            func makeMeetingsConfig(for mode: MeetingStoreMode) -> ModelConfiguration {
                switch mode {
                case .local:
                    return ModelConfiguration(
                        "meetings",
                        schema: schema,
                        url: storeURL,
                        cloudKitDatabase: .none
                    )
                case .cloudKit(let containerIdentifier):
                    return ModelConfiguration(
                        "meetings",
                        schema: schema,
                        url: storeURL,
                        cloudKitDatabase: .private(containerIdentifier)
                    )
                }
            }

            // Attempt CloudKit first on provisioned devices; a synchronous
            // construction failure falls back to the local persistent store
            // exactly once (resolveStore) instead of crashing at launch.
            let (resolvedMode, container, fallbackError) = try MeetingStoreModePolicy.resolveStore(
                selectedMode: meetingStoreMode,
                factory: { mode -> ModelContainer in
                    let configuration = makeMeetingsConfig(for: mode)
                    return try ModelContainer(for: schema, configurations: configuration)
                }
            )
            if let fallbackError {
                logger.warning("CloudKit meeting notes storage is unavailable; using the local store. CloudKit error: \(fallbackError.localizedDescription, privacy: .public)")
            }
            switch resolvedMode {
            case .local:
                logger.info("Meeting notes storage is using local-only mode.")
            case .cloudKit(let cloudContainerIdentifier):
                logger.info("Meeting notes storage is using CloudKit private database sync (\(cloudContainerIdentifier, privacy: .public)).")
            }

            self.container = container
            _meetingSession = StateObject(wrappedValue: IOSMeetingSession(modelContext: container.mainContext))
        } catch {
            fatalError("Whisper Pro iOS could not initialize meeting storage: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(meetingSession)
                .modelContainer(container)
        }
    }
}
