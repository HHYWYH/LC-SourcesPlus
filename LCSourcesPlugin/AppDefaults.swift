import Foundation

/// Where 源浏览器 persists its own preferences (favorites, ignored
/// versions, caches, ...).
///
/// IPA edition: the app's standard defaults (inside its guest container).
/// dylib edition: the code runs inside the LiveContainer host process,
/// whose standard defaults belong to LiveContainer itself, so use a
/// dedicated suite instead of polluting the host's preferences. The two
/// editions therefore do not share favorites/ignored versions.
enum AppDefaults {
    static let store: UserDefaults = {
        let store = UserDefaults(suiteName: "com.jhon.sourcesplus") ?? .standard
        // One-time migration from the pre-2.0 suite (favorites,
        // ignored updates, history, manual sources).
        if !store.bool(forKey: "MigratedFromLCSourcesPlugin"),
           let old = UserDefaults(suiteName: "com.jhon.lcsourcesplugin.dylib") {
            for (key, value) in old.dictionaryRepresentation()
            where store.object(forKey: key) == nil {
                store.set(value, forKey: key)
            }
            store.set(true, forKey: "MigratedFromLCSourcesPlugin")
        }
        return store
    }()
}
