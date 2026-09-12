import Foundation

/// Test-host admission is fail-closed. Never infer isolation from XCTest alone.
/// The caller must supply a fresh root, an already-isolated Foundation home,
/// and a background-only product before any app services are constructed.
enum HeadlessTestLaunchPolicy {
    static func permitsLaunch(root: String?, home: String, fixedHome: String?,
                              applicationSupport: String, backgroundOnly: Bool) -> Bool {
        guard let root, let fixedHome, root.hasPrefix("/"), root != "/",
              root == home, root == fixedHome, backgroundOnly,
              URL(fileURLWithPath: root).standardizedFileURL.path == root,
              URL(fileURLWithPath: applicationSupport).standardizedFileURL.path == applicationSupport
        else { return false }
        return applicationSupport.hasPrefix(root + "/")
    }
}
