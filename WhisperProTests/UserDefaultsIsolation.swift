import Foundation

/// Scoped, serialized isolation for tests that mutate UserDefaults.standard.
/// Swift Testing runs suites in parallel; without save/restore + removal of the
/// mutated keys, tests that assert *registered* defaults observe values left
/// behind by sibling suites (e.g. SelectedLanguage=fi leaking into
/// selectedLanguageDefaultsToAuto). Restores every touched key afterwards and
/// serializes mutations across concurrently running tests via a global lock.
struct UserDefaultsIsolation {
    private static let lock = NSLock()

    /// Runs `body` with `mutations` applied on top of the current defaults:
    /// each prior value is saved, then the key is REMOVED first (so registered
    /// defaults are observable), then the new value is set. All prior values
    /// are restored when body finishes or throws. Call from @MainActor tests so
    /// mutations stay serialized on one actor as well as under the global lock.
    @MainActor
    static func withIsolatedDefaults(
        _ mutations: [String: Any?],
        _ body: () throws -> Void
    ) rethrows {
        try lock.withLock {
            var savedValues: [(key: String, value: Any?)] = []
            for key in mutations.keys {
                let original = UserDefaults.standard.object(forKey: key)
                savedValues.append((key, original))
                // Remove before setting so register(defaults:) is observable;
                // removeObject also clears any value persisted by earlier tests.
                UserDefaults.standard.removeObject(forKey: key)
            }
            defer {
                for entry in savedValues {
                    if let value = entry.value {
                        UserDefaults.standard.set(value, forKey: entry.key)
                    } else {
                        UserDefaults.standard.removeObject(forKey: entry.key)
                    }
                }
            }
            for (key, value) in mutations {
                if let value {
                    UserDefaults.standard.set(value, forKey: key)
                }
            }
            try body()
        }
    }
}
