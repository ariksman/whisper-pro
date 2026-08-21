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
            let configuration: ModelConfiguration
            switch meetingStoreMode {
            case .local:
                configuration = ModelConfiguration(
                    "meetings",
                    schema: schema,
                    url: storeURL,
                    cloudKitDatabase: .none
                )
                logger.info("Meeting notes storage is using local-only mode.")
            case .cloudKit(let containerIdentifier):
                configuration = ModelConfiguration(
                    "meetings",
                    schema: schema,
                    url: storeURL,
                    cloudKitDatabase: .private(containerIdentifier)
                )
                logger.info("Meeting notes storage is using CloudKit private database sync.")
            }

            let container = try ModelContainer(for: schema, configurations: configuration)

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
