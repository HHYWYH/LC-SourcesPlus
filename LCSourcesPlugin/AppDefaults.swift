import Foundation

/// Where Sources+ persists its own preferences (favorites, ignored
/// versions, history, ...). The code runs inside the LiveContainer
/// host process, whose standard defaults belong to LiveContainer
/// itself, so use a dedicated suite instead of polluting them.
enum AppDefaults {
    static let store: UserDefaults = {
        let store = UserDefaults(suiteName: "com.jhon.sourcesplus") ?? .standard
        // One-time migration from the pre-2.0 suite (favorites,
        // ignored updates, history, sources).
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
