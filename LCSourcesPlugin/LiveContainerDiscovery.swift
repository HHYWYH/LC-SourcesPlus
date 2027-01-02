/// Reads what LiveContainer already knows, from the host process:
/// - Added source URLs live in the host's UserDefaults under
///   `LCAltStoreSourceURLs` (read once to seed the managed list).
/// - Installed guest apps live in Documents/Applications and the
///   app-group LiveContainer/Applications (file-scan fallback when
///   the official add-on channel is unavailable).
import Foundation
import ObjectiveC

enum LiveContainerDiscovery {
    static let sourceURLsKey = "LCAltStoreSourceURLs"
    static let managedSourceURLsKey = "ManagedSourceURLs"
    static let managedSourcesSeededKey = "ManagedSourcesSeeded"
    static let disabledSourceURLsKey = "DisabledSourceURLs"
    static let defaultSourcesSeededKey = "DefaultSourcesSeeded"

    /// Sources added once so a fresh install is not empty.
    /// Ordinary managed sources afterwards: can be disabled or
    /// deleted, and deletion is not undone on next launch.
    static let defaultSourceURLs: [URL] = [
        "https://apps.altstore.io",
        "https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps.json",
        "https://community-apps.sidestore.io/sidecommunity.json",
        "https://alt.getutm.app",
        "https://provenance-emu.com/apps.json",
    ].compactMap(URL.init(string:))
    /// Preset display names so disabled defaults still show
    /// their real name before any fetch happens.
    static let defaultSourceNames: [String: String] = [
        "https://apps.altstore.io": "AltStore",
        "https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps.json": "AltGallery",
        "https://community-apps.sidestore.io/sidecommunity.json": "SideStore Team Picks",
        "https://alt.getutm.app": "UTM Repository",
        "https://provenance-emu.com/apps.json": "Provenance Emulator",
    ]
    /// All defaults start disabled; the user enables the
    /// ones they want in Manage Sources.
    static let appGroupIDs = ["group.com.kdt.livecontainer",
                              "group.com.SideStore.SideStore"]

    struct ScanLocation: Sendable, Hashable {
        var path: String
        var count: Int
        var exists: Bool
    }

    struct Result: Sendable {
        var homePath: String?
        var sourceURLs: [URL] = []
        var installedApps: [InstalledApp] = []
        var installedFromOfficialAPI = false
        /// How many installed apps were found by live scanning this run.
        var scannedInstalledCount = 0
        /// Real app-group container path resolved via LCSharedUtils, if any.
        var appGroupPath: String?
        /// Every directory scanned for installed apps, with hit counts,
        /// for the diagnostics sheet.
        var scanLocations: [ScanLocation] = []
    }

    /// Official add-on channel (LC nightly 2026-12-27+):
    /// LCUITweakHelper.apps()/hiddenApps() return LCAppModel
    /// objects. Not in the public header yet, so probe at
    /// runtime; nil means fall back to file scanning.
    @MainActor
    static func officialInstalledApps() -> [InstalledApp]? {
        guard let cls = NSClassFromString("LCUITweakHelper") else { return nil }
        typealias Fn = @convention(c) (AnyClass, Selector) -> NSArray
        var models: [AnyObject] = []
        for name in ["apps", "hiddenApps"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getClassMethod(cls, selector) else { return nil }
            let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
            models += fn(cls, selector) as [AnyObject]
        }
        var result: [InstalledApp] = []
        for model in models {
            guard let info = model.value(forKey: "appInfo") as? NSObject,
                  let bundleID = info.perform(NSSelectorFromString("bundleIdentifier"))?
                      .takeUnretainedValue() as? String,
                  !bundleID.isEmpty else { continue }
            let version = info.perform(NSSelectorFromString("version"))?
                .takeUnretainedValue() as? String
            let name = info.perform(NSSelectorFromString("displayName"))?
                .takeUnretainedValue() as? String
            let bundlePath = info.perform(NSSelectorFromString("bundlePath"))?
                .takeUnretainedValue() as? String ?? ""
            var build: String?
            if !bundlePath.isEmpty,
               let plist = NSDictionary(contentsOfFile: bundlePath + "/Info.plist") {
                build = plist["CFBundleVersion"] as? String
            }
            result.append(InstalledApp(
                bundleIdentifier: bundleID,
                name: name ?? bundleID,
                version: version,
                buildVersion: build,
                bundlePath: bundlePath))
        }
        return result
    }

    static var homePath: String? {
        let value = ProcessInfo.processInfo.environment["LC_HOME_PATH"]
        return (value?.isEmpty == false) ? value : nil
    }

    /// The REAL app-group container path. Shared apps live at
    /// `<appGroupPath>/LiveContainer/Applications`, but LC's guest hook
    /// intercepts `containerURL(forSecurityApplicationGroupIdentifier:)`:
    /// only LC's real team-based group id returns this path, other ids
    /// (including our hardcoded guesses) are redirected to an empty
    /// `LiveContainer/Data/AppGroup/<id>` folder. So ask LC itself via
    /// the ObjC runtime: `+[LCSharedUtils appGroupPath]`, falling back
    /// to the `+[NSUserDefaults lcAppGroupPath]` category.
    static func realAppGroupPath() -> URL? {
        for (className, selectorName) in [("LCSharedUtils", "appGroupPath"),
                                          ("NSUserDefaults", "lcAppGroupPath")] {
            guard let object = classMethodObject(className: className,
                                                 selectorName: selectorName)
            else { continue }
            if let url = object as? URL { return url }
            if let path = object as? String, !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return nil
    }

    private static func classMethodObject(className: String,
                                          selectorName: String) -> AnyObject? {
        guard let cls = NSClassFromString(className) else { return nil }
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getClassMethod(cls, selector) else { return nil }
        typealias IMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let imp = unsafeBitCast(method_getImplementation(method), to: IMP.self)
        return imp(cls, selector)?.takeUnretainedValue()
    }

    static func discover() -> Result {
        var result = Result(homePath: homePath)
        var scanned: [InstalledApp] = []
        var knownPaths = Set<String>()
        var scannedDirs = Set<String>()
        func scan(_ dir: URL) {
            guard scannedDirs.insert(dir.path).inserted else { return }
            let apps = installedApps(in: dir)
            result.scanLocations.append(ScanLocation(
                path: dir.path, count: apps.count,
                exists: FileManager.default.fileExists(atPath: dir.path)))
            for app in apps where knownPaths.insert(app.bundlePath).inserted {
                scanned.append(app)
            }
        }

        result.sourceURLs = hostSourceURLs() ?? []
        if let homePath {
            let home = URL(fileURLWithPath: homePath, isDirectory: true)
            scan(home.appendingPathComponent(
                "Documents/Applications", isDirectory: true))
        }
        // Shared apps live in the REAL app group at
        // LiveContainer/Applications. Resolve that path from LC itself;
        // hardcoded group ids are redirected by LC's guest hook to an
        // empty folder, so they are only a fallback.
        let groupLayouts = ["LiveContainer/Applications",
                            "LiveContainer/Shared/Applications",
                            "Applications",
                            "Shared/Applications"]
        if let groupPath = realAppGroupPath() {
            result.appGroupPath = groupPath.path
            for relative in groupLayouts {
                scan(groupPath.appendingPathComponent(relative, isDirectory: true))
            }
        }
        for groupID in appGroupIDs {
            guard let group = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: groupID) else { continue }
            for relative in groupLayouts {
                scan(group.appendingPathComponent(relative, isDirectory: true))
            }
        }

        result.scannedInstalledCount = scanned.count
        result.installedApps = scanned
        result.installedApps.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return result
    }

    // MARK: Sources

    /// Source URLs straight from the host's standard defaults.
    static func hostSourceURLs() -> [URL]? {
        UserDefaults.standard.stringArray(forKey: sourceURLsKey)?
            .compactMap(parseSourceURLString)
    }
    /// The plugin's own source list (2.0+: self-managed, no sync
    /// with LiveContainer's native list).
    static var managedSourceURLs: [URL] {
        get {
            (AppDefaults.store.stringArray(forKey: managedSourceURLsKey) ?? [])
                .compactMap(parseSourceURLString)
        }
        set {
            AppDefaults.store.set(newValue.map(\.absoluteString),
                                  forKey: managedSourceURLsKey)
        }
    }

    static var disabledSourceURLs: Set<String> {
        get { Set(AppDefaults.store.stringArray(forKey: disabledSourceURLsKey) ?? []) }
        set { AppDefaults.store.set(Array(newValue), forKey: disabledSourceURLsKey) }
    }

    /// Sources may be remote URLs or local files added by path.
    static func parseSourceURLString(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("/") { return URL(fileURLWithPath: value) }
        guard let url = URL(string: value),
              ["http", "https", "file"].contains(url.scheme ?? "") else { return nil }
        return url
    }

    // MARK: Installed apps

    static func installedApps(in applicationsDir: URL) -> [InstalledApp] {
        guard let bundles = try? FileManager.default.contentsOfDirectory(
            at: applicationsDir, includingPropertiesForKeys: nil) else { return [] }
        return bundles
            .filter { $0.pathExtension.lowercased() == "app" }
            .compactMap(installedApp(at:))
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func installedApp(at bundleURL: URL) -> InstalledApp? {
        guard let info = plistDictionary(at: bundleURL.appendingPathComponent("Info.plist")) else {
            return nil
        }
        // LiveContainer may rewrite the bundle id; the original is kept in
        // LCAppInfo.plist under LCOrignalBundleIdentifier (sic).
        let lcInfo = plistDictionary(at: bundleURL.appendingPathComponent("LCAppInfo.plist"))
        let originalID = stringValue(lcInfo?["LCOrignalBundleIdentifier"])
        let bundleID = (originalID?.isEmpty == false)
            ? originalID!
            : stringValue(info["CFBundleIdentifier"])
        guard let bundleID, !bundleID.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        let name = stringValue(info["CFBundleDisplayName"])
            ?? stringValue(info["CFBundleName"])
            ?? bundleURL.deletingPathExtension().lastPathComponent
        // Aliases: every identifier this install might be listed under in
        // a source, so matching does not depend on one exact spelling.
        let relativeStem = stringValue(lcInfo?["relativeBundlePath"]).map {
            BundleID.folderStemAlias(
                URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent)
        }
        let aliases = [originalID,
                       stringValue(info["CFBundleIdentifier"]),
                       BundleID.folderStemAlias(
                           bundleURL.deletingPathExtension().lastPathComponent),
                       relativeStem]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return InstalledApp(
            bundleIdentifier: bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
            bundleIDAliases: aliases,
            name: name,
            version: stringValue(info["CFBundleShortVersionString"]),
            buildVersion: stringValue(info["CFBundleVersion"]),
            bundlePath: bundleURL.path
        )
    }

    static func plistDictionary(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) else { return nil }
        return object as? [String: Any]
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

}
