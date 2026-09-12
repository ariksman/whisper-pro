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

    /// Resolves the selected store mode through a construction factory. The
    /// factory receives the mode to construct FOR and is responsible for
    /// building the matching ModelConfiguration(s) and ModelContainer — so a
    /// CloudKit configuration is never even constructed unless `.cloudKit` is
    /// being attempted.
    ///
    /// Fallback contract (restored regression cover): `.local` constructs local
    /// only and never attempts CloudKit. `.cloudKit` is attempted exactly once;
    /// a *synchronous* thrown error falls back to the local persistent store
    /// exactly once, so a transient CloudKit construction failure degrades to
    /// local storage instead of in-memory-for-everything (macOS) or a crash
    /// (iOS). If the local fallback also throws, the LOCAL error propagates.
    ///
    /// Returns the mode that actually constructed, the factory's artifact (the
    /// container), and the CloudKit error that triggered the fallback (nil
    /// unless `.cloudKit` fell back to `.local`) so callers can warn with
    /// diagnostics.
    static func resolveStore<T>(
        selectedMode: MeetingStoreMode,
        factory: (MeetingStoreMode) throws -> T
    ) throws -> (mode: MeetingStoreMode, artifact: T, fallbackError: (any Error)?) {
        switch selectedMode {
        case .local:
            let artifact = try factory(.local)
            return (.local, artifact, nil)
        case .cloudKit:
            do {
                let artifact = try factory(selectedMode)
                return (selectedMode, artifact, nil)
            } catch {
                // One synchronous retry with the persistent local store — never
                // a second CloudKit attempt.
                let artifact = try factory(.local)
                return (.local, artifact, error)
            }
        }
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
