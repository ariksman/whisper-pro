import Foundation

/// Keep snapshot output inside the same disposable home as the hosted tests.
/// Non-headless test runs still use a unique temporary directory, never shared
/// fixed /tmp filenames that could overwrite another worker's evidence.
enum TestArtifacts {
    private static let fallbackRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("WhisperProTests-" + UUID().uuidString, isDirectory: true)

    static func url(for suggestedPath: String) throws -> URL {
        let root = ProcessInfo.processInfo.environment["WHISPERPRO_TEST_ROOT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? fallbackRoot
        let directory = root.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(URL(fileURLWithPath: suggestedPath).lastPathComponent)
    }
}
