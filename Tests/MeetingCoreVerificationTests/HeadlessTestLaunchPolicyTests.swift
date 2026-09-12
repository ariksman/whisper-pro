import XCTest
@testable import MeetingCoreVerification

final class HeadlessTestLaunchPolicyTests: XCTestCase {
    func testRejectsNonCanonicalPaths() {
        XCTAssertFalse(HeadlessTestLaunchPolicy.permitsLaunch(root: "/task/test-home/..",
            home: "/task/test-home/..", fixedHome: "/task/test-home/..",
            applicationSupport: "/task/test-home/../Library", backgroundOnly: true))
    }

    func testRequiresExplicitMatchingRootAndBackgroundOnlyProduct() {
        let root = "/task/test-home"
        func allows(_ requested: String?, _ home: String = "/task/test-home",
                    _ fixed: String? = "/task/test-home", _ support: String = "/task/test-home/Library/Application Support",
                    _ background: Bool = true) -> Bool {
            HeadlessTestLaunchPolicy.permitsLaunch(root: requested, home: home,
                fixedHome: fixed, applicationSupport: support, backgroundOnly: background)
        }
        XCTAssertTrue(allows(root))
        XCTAssertFalse(allows(nil))
        XCTAssertFalse(allows(root, "/Users/real"))
        XCTAssertFalse(allows(root, root, nil))
        XCTAssertFalse(allows(root, root, root, "/Users/real/Library/Application Support"))
        XCTAssertFalse(allows(root, root, root, root + "-other/Library"))
        XCTAssertFalse(allows(root, root, root, root + "/Library", false))
        XCTAssertFalse(allows("/", "/", "/", "/Library"))
    }
}
