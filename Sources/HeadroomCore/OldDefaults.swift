import Foundation

/// Version 0.1.0 was called `local.headroom`, and macOS files an app's preferences under its identifier.
/// The first start under the new one brings them along.
public enum OldDefaults {
    public static let identifier = "local.headroom"
    private static let done = "broughtOldDefaults"

    /// Copies what the old identifier had stored and this one has not, once. The old file is left as it is.
    public static func bring(from old: String = identifier, to defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: done) else { return }
        for (key, value) in defaults.persistentDomain(forName: old) ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: done)
    }
}
