#if WHISPERPRO_HEADLESS_TESTING
import AppKit
import Foundation
import OSLog
import ObjectiveC
import SwiftData

/// A separate entry point, not a conditional inside SwiftUI App.init: none of
/// WhisperProApp's property wrappers, service singletons, scenes, AppDelegate,
/// menu extras, shortcuts, migrations or cleanup jobs are constructed here.
@main
@MainActor
enum HeadlessTestHost {
    static var container: ModelContainer?
    static var defaults: UserDefaults?
    static var defaultsDomain: String?

    private static func refuse(_ message: String, line: Int) -> Never {
        fputs("Headless XCTest refused at line \(line): \(message)\n", stderr)
        exit(78)
    }

    static func main() {
        let env = ProcessInfo.processInfo.environment
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard HeadlessTestLaunchPolicy.permitsLaunch(
            root: env["WHISPERPRO_TEST_ROOT"], home: NSHomeDirectory(),
            fixedHome: env["CFFIXED_USER_HOME"], applicationSupport: support.path,
            backgroundOnly: Bundle.main.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool == true
        ), Bundle.main.bundleIdentifier == "com.prakashjoshipax.WhisperPro.HeadlessTests" else {
            fputs("Headless XCTest refused: isolated home/background-only identity not established.\n", stderr)
            exit(78)
        }
        let root = URL(fileURLWithPath: env["WHISPERPRO_TEST_ROOT"]!, isDirectory: true)
        // Check the actual Foundation resolution, including symlinks, before any
        // defaults or store access. The harness creates this fresh directory.
        guard root.resolvingSymlinksInPath().path == root.path,
              support.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { refuse("isolation invariant failed", line: #line) }

        // macOS cfprefsd uses the login user's home even with CFFIXED_USER_HOME.
        // Use a native absolute-path suite and replace ONLY this test process's
        // standardUserDefaults getter, before any app services/defaults are used.
        // Do NOT use Library/Preferences here: cfprefsd recognizes that suffix
        // and normalizes it back to the login user's preferences directory.
        // The public Objective-C runtime hook is compiled out of production.
        let domain = root.appendingPathComponent("headless-defaults").path
        guard let isolated = UserDefaults(suiteName: domain),
              let getter = class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard))
        else { refuse("isolation invariant failed", line: #line) }
        let replacement: @convention(block) (AnyObject) -> UserDefaults = { _ in isolated }
        method_setImplementation(getter, imp_implementationWithBlock(replacement))
        guard UserDefaults.standard === isolated else { refuse("isolation invariant failed", line: #line) }
        defaults = isolated
        defaultsDomain = domain
        isolated.set(root.path, forKey: "HeadlessDefaultsRoot")
        guard isolated.synchronize(),
              FileManager.default.fileExists(atPath: domain + ".plist") else { refuse("isolation invariant failed", line: #line) }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        AppDefaults.registerDefaults()
        do {
            let schema = Schema([Transcription.self, VocabularyWord.self, WordReplacement.self,
                SessionMetric.self, CoachNote.self, MeetingNote.self, TypedDailyMetric.self,
                ProcessedLog.self, TypedPromptSignature.self])
            // Exercise the production storage factory, but ONLY inside the verified
            // test home. currentMode() must select local before constructing stores.
            container = try WhisperProApp.createPersistentContainer(schema: schema,
                logger: Logger(subsystem: "WhisperPro.HeadlessTests", category: "Storage"))
            let stores = container!.configurations.map { $0.url.path }.sorted()
            guard stores.allSatisfy({ $0.hasPrefix(root.path + "/") }),
                  MeetingStoreModePolicy.currentMode() == .local else { refuse("isolation invariant failed", line: #line) }
            let receipt: [String: Any] = ["home": NSHomeDirectory(), "applicationSupport": support.path,
                "stores": stores, "cloudKit": false, "activationPolicy": "prohibited",
                "productionAppInitialized": false, "bundleID": Bundle.main.bundleIdentifier!,
                "defaultsFile": domain + ".plist"]
            try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
                .write(to: root.appendingPathComponent("headless-receipt.json"))
            print("HEADLESS_TEST_ISOLATION \(root.path)/headless-receipt.json")
        } catch {
            fputs("Headless XCTest isolated storage failed: \(error)\n", stderr)
            exit(78)
        }
        // XCTest needs a main event loop, not SwiftUI's App/WindowGroup machinery.
        if CommandLine.arguments.contains("--verify-isolation-only") { return }
        app.run()
    }
}
#endif
