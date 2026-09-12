#if WHISPERPRO_HEADLESS_TESTING
import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import WhisperPro

@MainActor
struct HeadlessHostIsolationTests {
    @Test func hostUsesOnlyIsolatedLocalStoresAndCannotActivate() throws {
        let root = try #require(ProcessInfo.processInfo.environment["WHISPERPRO_TEST_ROOT"])
        #expect(NSHomeDirectory() == root)
        #expect(Bundle.main.bundleIdentifier == "com.prakashjoshipax.WhisperPro.HeadlessTests")
        #expect(NSApplication.shared.activationPolicy() == .prohibited)
        #expect(NSApplication.shared.delegate == nil)
        let container = try #require(HeadlessTestHost.container)
        #expect(!container.configurations.isEmpty)
        for config in container.configurations {
            #expect(config.url.path.hasPrefix(root + "/"))
        }
        #expect(MeetingStoreModePolicy.currentMode() == .local)
        #expect(FileManager.default.fileExists(atPath: root + "/headless-receipt.json"))
    }

    @Test func appStorageWritesUseTheSameIsolatedDefaultsFile() throws {
        let domain = try #require(HeadlessTestHost.defaultsDomain)
        let storage = AppStorage(wrappedValue: "", "HeadlessAppStorageProbe")
        storage.wrappedValue = "isolated-app-storage"
        #expect(UserDefaults.standard.synchronize())
        let data = try Data(contentsOf: URL(fileURLWithPath: domain + ".plist"))
        let physical = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(physical?["HeadlessAppStorageProbe"] as? String == "isolated-app-storage")
    }

    @Test func defaultsWritesHaveADedicatedHostDomain() throws {
        let root = try #require(ProcessInfo.processInfo.environment["WHISPERPRO_TEST_ROOT"])
        let domain = try #require(HeadlessTestHost.defaultsDomain)
        #expect(domain.hasPrefix(root + "/"))
        #expect(UserDefaults.standard === HeadlessTestHost.defaults)
        UserDefaults.standard.set("isolated-test-value", forKey: "HeadlessIsolationReceipt")
        #expect(UserDefaults.standard.synchronize())
        #expect(UserDefaults.standard.persistentDomain(forName: domain)?["HeadlessIsolationReceipt"] as? String
            == "isolated-test-value")
        let data = try Data(contentsOf: URL(fileURLWithPath: domain + ".plist"))
        let physical = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(physical?["HeadlessIsolationReceipt"] as? String == "isolated-test-value")
    }
}
#endif
