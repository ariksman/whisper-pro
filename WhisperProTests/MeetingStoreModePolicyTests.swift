import Testing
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
}
