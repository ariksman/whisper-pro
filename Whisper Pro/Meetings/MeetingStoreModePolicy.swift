import Foundation

#if os(macOS)
import Security
#endif

/// Decides whether meeting notes sync through CloudKit or stay local BEFORE any
/// CloudKit-enabled ModelConfiguration is constructed. Constructing a CloudKit
/// container in a process whose code signature lacks the iCloud entitlements
/// aborts (CoreData CloudKit queue SIGTRAP), so the decision must happen first.
///
/// The pure decision seam below is shared across platforms and touches no OS
/// APIs. Entitlement *probing* is macOS-only, using public Security.framework
/// SecTask APIs. iOS deliberately performs no runtime entitlement probing:
/// SecTask symbols are not exposed by the iOS Swift Security module and would be
/// private-API risk. iOS instead selects local mode under XCTest and in the
/// simulator, and trusts the checked-in target entitlements on provisioned
/// devices (with a local fallback if CloudKit construction still fails).
enum MeetingStoreMode: Equatable {
    case local
    case cloudKit(containerIdentifier: String)
}

struct MeetingStoreModePolicy {
    static let productionContainerIdentifier = "iCloud.com.prakashjoshipax.WhisperPro"

    /// Pure decision function. Local wins whenever anything is off: running
    /// under XCTest, missing team identifier (ad-hoc / unsigned build), or the
    /// process not carrying the required iCloud container entitlement.
    /// Properly signed production builds with the required container get CloudKit.
    static func selectMode(
        isRunningXCTest: Bool,
        teamIdentifierPresent: Bool,
        requiredContainerIdentifier: String,
        entitledContainerIdentifiers: [String]
    ) -> MeetingStoreMode {
        guard !isRunningXCTest,
              teamIdentifierPresent,
              entitledContainerIdentifiers.contains(requiredContainerIdentifier) else {
            return .local
        }

        return .cloudKit(containerIdentifier: requiredContainerIdentifier)
    }

    static func currentMode(
        requiredContainerIdentifier: String = productionContainerIdentifier,
        processInfo: ProcessInfo = .processInfo
    ) -> MeetingStoreMode {
        let runningXCTest = isRunningXCTest(environment: processInfo.environment)

        #if os(macOS)
        return selectMode(
            isRunningXCTest: runningXCTest,
            teamIdentifierPresent: currentProcessTeamIdentifier()?.isEmpty == false,
            requiredContainerIdentifier: requiredContainerIdentifier,
            entitledContainerIdentifiers: currentProcessICloudContainerIdentifiers()
        )
        #elseif os(iOS)
        #if targetEnvironment(simulator)
        // Simulator builds are never CloudKit-provisioned; stay local.
        return .local
        #else
        if runningXCTest {
            return .local
        }
        // Provisioned production device: the checked-in target entitlements
        // (WhisperProIOS.entitlements) carry the required container.
        return .cloudKit(containerIdentifier: requiredContainerIdentifier)
        #endif
        #else
        _ = requiredContainerIdentifier
        return .local
        #endif
    }

    static func isRunningXCTest(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCInjectBundleInto"] != nil
            || environment["DYLD_INSERT_LIBRARIES"]?.contains("XCTest") == true
    }

    #if os(macOS)
    /// Reads one entitlement of the running process via public Security APIs.
    /// Returns nil when absent — including ad-hoc signatures, which carry no
    /// entitlements at all.
    private static func secTaskEntitlementValue(_ key: String) -> CFTypeRef? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
    }

    private static func currentProcessICloudContainerIdentifiers() -> [String] {
        guard let entitlement = secTaskEntitlementValue("com.apple.developer.icloud-container-identifiers") else {
            return []
        }
        return entitlement as? [String] ?? []
    }

    private static func currentProcessTeamIdentifier() -> String? {
        guard let entitlement = secTaskEntitlementValue("com.apple.developer.team-identifier") else {
            return nil
        }
        return entitlement as? String
    }
    #endif
}
