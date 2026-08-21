import Testing
import Foundation
@testable import WhisperPro

/// Regression cover for MeetingStoreModePolicy: the pure decision seam must
/// force local storage BEFORE any CloudKit ModelContainer is constructed in
/// processes that cannot use CloudKit (XCTest runs, ad-hoc/unsigned builds,
/// wrong iCloud container), while properly signed production keeps CloudKit.
struct MeetingStoreModePolicyTests {
    private let productionContainer = "iCloud.com.prakashjoshipax.WhisperPro"

    private func mode(
        xctest: Bool = false,
        teamPresent: Bool = true,
        containers: [String]
    ) -> MeetingStoreMode {
        MeetingStoreModePolicy.selectMode(
            isRunningXCTest: xctest,
            teamIdentifierPresent: teamPresent,
            requiredContainerIdentifier: productionContainer,
            entitledContainerIdentifiers: containers
        )
    }

    @Test func runningXCTestSelectsLocalEvenWhenFullyEntitled() {
        #expect(mode(xctest: true, teamPresent: true, containers: [productionContainer]) == .local)
    }

    @Test func missingTeamIdentifierAdHocSelectsLocal() {
        #expect(mode(xctest: false, teamPresent: false, containers: [productionContainer]) == .local)
    }

    @Test func noICloudContainerEntitlementSelectsLocal() {
        #expect(mode(containers: []) == .local)
    }

    @Test func mismatchedContainerEntitlementSelectsLocal() {
        #expect(mode(containers: ["iCloud.com.example.OtherApp"]) == .local)
    }

    @Test func properlySignedProductionWithRequiredContainerSelectsCloudKit() {
        let selected = mode(xctest: false, teamPresent: true, containers: [
            "iCloud.com.example.OtherApp",
            productionContainer,
        ])

        #expect(selected == .cloudKit(containerIdentifier: productionContainer))
    }

    /// The macOS runtime probe must agree with the pure seam on this machine's
    /// unsigned/ad-hoc test process: XCTest active -> local, never CloudKit.
    @Test func currentModeUnderMacOSXCTestIsAlwaysLocal() {
        let mode = MeetingStoreModePolicy.currentMode()

        #expect(mode == .local)
    }

    // MARK: - resolveStore: synchronous CloudKit -> local fallback seam

    /// Records each construction attempt so the fallback contract is proven by
    /// observation, not just outcomes. Reference semantics: the closure keeps
    /// appending after makeFactory returns.
    private final class FactoryCallLog {
        struct Call: Equatable {
            var mode: MeetingStoreMode
            var attempt: Int
        }

        private let lock = NSLock()
        private var calls: [Call] = []

        var recorded: [Call] {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }

        func append(_ call: Call) {
            lock.lock()
            defer { lock.unlock() }
            calls.append(call)
        }
    }

    /// Regression cover for the synchronous local-store fallback: a properly
    /// entitled production process that hits a *synchronous* CloudKit
    /// ModelContainer error must retry once with the local persistent store
    /// instead of escalating to in-memory storage (macOS) or fatalErrors (iOS).
    /// The closure-based factory keeps this deterministic without constructing
    /// real ModelContainers.
    private func makeFactory(
        cloudKitResult: Result<Void, Error>,
        localResult: Result<Void, Error> = .success(())
    ) -> (log: FactoryCallLog, factory: (MeetingStoreMode) throws -> Void) {
        let log = FactoryCallLog()
        var attempt = 0

        let factory: (MeetingStoreMode) throws -> Void = { selectedMode in
            attempt += 1
            log.append(FactoryCallLog.Call(mode: selectedMode, attempt: attempt))

            switch selectedMode {
            case .local:
                try localResult.get()
            case .cloudKit:
                try cloudKitResult.get()
            }
        }

        return (log, factory)
    }

    @Test func resolveStoreLocalModeNeverAttemptsCloudKit() throws {
        // If CloudKit were attempted here, the factory would throw and the
        // call below would fail — proving .local never touches CloudKit.
        let setup = makeFactory(
            cloudKitResult: .failure(NSError(domain: "test.cloudkit", code: 1)),
            localResult: .success(())
        )

        let (resolvedMode, _, fallbackError) = try MeetingStoreModePolicy.resolveStore(
            selectedMode: .local,
            factory: setup.factory
        )

        #expect(resolvedMode == .local)
        #expect(fallbackError == nil)
        #expect(setup.log.recorded == [FactoryCallLog.Call(mode: .local, attempt: 1)])
    }

    @Test func resolveStoreCloudKitSuccessUsesCloudKitExactlyOnce() throws {
        let setup = makeFactory(cloudKitResult: .success(()))

        let (resolvedMode, _, fallbackError) = try MeetingStoreModePolicy.resolveStore(
            selectedMode: .cloudKit(containerIdentifier: productionContainer),
            factory: setup.factory
        )

        #expect(resolvedMode == .cloudKit(containerIdentifier: productionContainer))
        #expect(fallbackError == nil)
        #expect(setup.log.recorded == [
            FactoryCallLog.Call(mode: .cloudKit(containerIdentifier: productionContainer), attempt: 1)
        ])
    }

    @Test func resolveStoreCloudKitThrowFallsBackToLocalExactlyOnce() throws {
        let setup = makeFactory(
            cloudKitResult: .failure(NSError(domain: "test.cloudkit", code: 2)),
            localResult: .success(())
        )

        let (resolvedMode, _, fallbackError) = try MeetingStoreModePolicy.resolveStore(
            selectedMode: .cloudKit(containerIdentifier: productionContainer),
            factory: setup.factory
        )

        #expect(resolvedMode == .local)
        #expect(fallbackError != nil, "fallback must surface the CloudKit error for warning logs")
        // Exactly one CloudKit attempt followed by exactly one local retry.
        #expect(setup.log.recorded == [
            FactoryCallLog.Call(mode: .cloudKit(containerIdentifier: productionContainer), attempt: 1),
            FactoryCallLog.Call(mode: .local, attempt: 2),
        ])
    }

    @Test func resolveStorePropagatesLocalFallbackError() {
        let setup = makeFactory(
            cloudKitResult: .failure(NSError(domain: "test.cloudkit", code: 3)),
            localResult: .failure(NSError(domain: "test.local", code: 4))
        )

        var caught: (any Error)?
        do {
            _ = try MeetingStoreModePolicy.resolveStore(
                selectedMode: .cloudKit(containerIdentifier: productionContainer),
                factory: setup.factory
            )
        } catch {
            caught = error
        }

        // The LOCAL error — not the CloudKit error — is the one that escapes.
        let nsError = caught as NSError?
        #expect(nsError?.domain == "test.local")
        #expect(nsError?.code == 4)
        #expect(setup.log.recorded == [
            FactoryCallLog.Call(mode: .cloudKit(containerIdentifier: productionContainer), attempt: 1),
            FactoryCallLog.Call(mode: .local, attempt: 2),
        ])
    }
}
