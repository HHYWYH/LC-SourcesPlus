import SwiftUI
import UIKit

/// Plugin catalog (LC-Dylib-Catalog): browse, detail, one-tap
/// import / uninstall (PluginImport.swift), update badge count.
struct CatalogPlugin: Identifiable, Equatable {
    let id: String
    let name: String
    let author: String
    let repo: String
    let descriptionZh: String?
    let descriptionEn: String?
    let category: String?
    let placement: String
    let installName: String
    let license: String?
    let sourceAvailable: Bool
    let selfMade: Bool
    let conflicts: [String]
    let overlaps: [String]
    let status: String
    let approvedVersion: String
    /// Optional catalog build number (approved.build); same-
    /// version updates compare it when both sides have one.
    let approvedBuild: Int?
    let approvedPublishedAt: String?
    let approvedUUIDs: [String]
    let approvedAssetURL: URL?
    let approvedSHA256: String?
    /// Documents-relative data folders the plugin creates,
    /// declared in the catalog; deleted after uninstall +
    /// restart. Only catalog-declared, validated paths.
    let dataPaths: [String]
    /// Star count baked into catalog.json at generation time;
    /// nil until the catalog workflow fills it.
    let stars: Int?
    /// Approved asset size in bytes, baked into catalog.json
    /// at generation time; nil on older catalogs.
    let size: Int?

    /// "2.1.0 (4)"; build 0 / absent shows version only.
    var approvedVersionText: String {
        if let approvedBuild, approvedBuild > 0 {
            return "\(approvedVersion) (\(approvedBuild))"
        }
        return approvedVersion
    }

    var localizedDescription: String? {
        let text = L10n.t(descriptionZh ?? descriptionEn ?? "",
                          descriptionEn ?? descriptionZh ?? "")
        return text.isEmpty ? nil : text
    }

    var placementLabel: String {
        switch placement {
        case "uiaddons": return "UIAddOns"
        case "global-inject":
            return L10n.t("旧式安装", "Legacy install")
        case "global": return L10n.t("全局", "Global")
        case "per-app": return L10n.t("单应用", "Per-app")
        default: return placement
        }
    }

    var activationText: String {
        switch placement {
        case "uiaddons":
            return L10n.t("放入 Tweaks/UIAddOns 并签名，彻底重启 LiveContainer 后生效。",
                          "Place in Tweaks/UIAddOns, sign, then fully restart LiveContainer.")
        case "global-inject":
            return L10n.t("旧式安装：放 Tweaks 根目录并开启「注入到 LiveContainer 自身」，重启后生效。新版 LiveContainer 兼容性未确认。",
                          "Legacy install: Tweaks root plus Load Tweaks to LiveContainer Itself, then restart. Compatibility with current LiveContainer is unconfirmed.")
        case "global":
            return L10n.t("放入 Tweaks/global，重新打开 guest 应用后生效。",
                          "Place in Tweaks/global, then reopen the guest app.")
        case "per-app":
            return L10n.t("放入目标应用的 tweak 文件夹，重新打开该应用后生效。",
                          "Place in the target app's tweak folder, then reopen that app.")
        default:
            return placement
        }
    }
    /// Tag parsed from the approved asset download URL
    /// (.../releases/download/<tag>/<asset>), if present.
    var releaseTag: String? {
        guard let url = approvedAssetURL else { return nil }
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "download"),
              i >= 1, parts[i - 1] == "releases",
              i + 1 < parts.count else { return nil }
        return parts[i + 1]
    }

    var releasePageURL: URL? {
        if let tag = releaseTag {
            return URL(string:
                "https://github.com/\(repo)/releases/tag/\(tag)")
        }
        return URL(string: "https://github.com/\(repo)/releases")
    }
}

/// Version marker convention (see LC-Dylib-Catalog README):
/// a dylib embeds `LCPluginVersion=<version>` and optionally
/// `LCPluginBuild=<build>` as plain strings so clients can
/// display the installed version of manually copied plugins.
/// Display only — update decisions never trust the marker.
enum PluginVersionMarker {
    // Sources+ embeds its own markers; keep in sync with
    // project.yml (validate.py checks).
    static let embeddedVersion = "LCPluginVersion=2.1.0"
    static let embeddedBuild = "LCPluginBuild=7"

    static func read(at url: URL) -> (version: String, build: String?)? {
        guard let data = try? Data(contentsOf: url,
                                   options: [.mappedIfSafe]),
              data.count <= 64 * 1024 * 1024,
              let version = value(of: "LCPluginVersion=", in: data)
        else { return nil }
        return (version, value(of: "LCPluginBuild=", in: data))
    }

    private static func value(of key: String, in data: Data) -> String? {
        let needle = [UInt8](key.utf8)
        guard data.count > needle.count else { return nil }
        var start = data.startIndex
        while let range = data.range(of: Data(needle),
                                     in: start..<data.endIndex) {
            var bytes: [UInt8] = []
            var i = range.upperBound
            while i < data.endIndex, bytes.count < 32 {
                let b = data[i]
                let v = Int(b)
                let ok = (48...57).contains(v) || (65...90).contains(v)
                    || (97...122).contains(v) || b == 46 || b == 43
                    || b == 45 || b == 95
                guard ok else { break }
                bytes.append(b)
                i += 1
            }
            // Must start with a digit; the bare key string in
            // scanner code is followed by a NUL and is skipped.
            if let first = bytes.first, (48...57).contains(Int(first)) {
                return String(bytes: bytes, encoding: .utf8)
            }
            start = range.upperBound
        }
        return nil
    }
}

enum PluginInstallState: Equatable {
    case notInstalled
    case installedApproved(version: String)
    case installedMarked(version: String, build: String?)
    case installedUnknownVersion

    var label: String {
        switch self {
        case .notInstalled:
            return L10n.t("未安装", "Not installed")
        case .installedApproved(let version):
            return L10n.t("已安装 v\(version)", "Installed v\(version)")
        case .installedMarked(let version, let build):
            if let build, build != version, build != "0" {
                return L10n.t("已安装 v\(version) (\(build))",
                              "Installed v\(version) (\(build))")
            }
            return L10n.t("已安装 v\(version)", "Installed v\(version)")
        case .installedUnknownVersion:
            return L10n.t("本地安装 · 版本未知", "Local install · unknown version")
        }
    }
}

@MainActor
final class PluginCatalogStore: ObservableObject {
    // Scan caches keyed by path|size|mtime so refreshInstallStates
    // does not re-parse every dylib on the main thread each time.
    private var uuidCache: [String: Set<String>] = [:]
    private var markerCache: [String: (version: String, build: String?)?] = [:]

    private func scanKey(_ url: URL) -> String {
        let v = try? url.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(url.path)|\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }
    private func cachedUUIDs(_ url: URL) -> Set<String> {
        let key = scanKey(url)
        if let hit = uuidCache[key] { return hit }
        let value = MachOUUIDs.read(at: url)
        uuidCache[key] = value
        return value
    }
    private func cachedMarker(_ url: URL) -> (version: String, build: String?)? {
        let key = scanKey(url)
        if let hit = markerCache[key] { return hit }
        let value = PluginVersionMarker.read(at: url)
        markerCache[key] = value
        return value
    }
    static let shared = PluginCatalogStore()
    static let catalogURL = URL(
        string: "https://raw.githubusercontent.com/HHYWYH/LC-Dylib-Catalog/main/catalog.json")!
    private static let cacheKey = "PluginCatalogCacheJSON"

    @Published private(set) var plugins: [CatalogPlugin] = []
    @Published private(set) var installStates: [String: PluginInstallState] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var usingCache = false
    /// Installed plugins with a newer approved version; merged
    /// into the tab badge by the coordinator.
    @Published private(set) var pluginUpdateCount = 0
    private static let recordsKey = "PluginInstallRecords"
    private static let riskKey = "PluginImportRiskAcknowledged"
    private static let oneTapKey = "PluginOneTapImportEnabled"
    private static let pendingCleanupKey = "PluginPendingDataCleanup"
    private static let pluginSourceKey = "PluginSourceEnabled"
    private static let notesCacheKey = "PluginReleaseNotesCache"
    private static let ignoredKey = "PluginIgnoredUpdateVersions"
    /// Ignored plugin updates, keyed "pluginID|version". Only
    /// that version is ignored; a newer catalog version prompts
    /// again. Mirrors the IPA ignored-versions behaviour.
    @Published private(set) var ignoredPluginUpdates: Set<String> = []
    /// Shown once after pending data cleanup ran at launch.
    @Published var cleanupNotice: String?
    /// One-tap import is opt-in (default off, like Silent
    /// Install). Absent key reads false, so new and upgrading
    /// users both start off; existing install records are
    /// untouched.
    @Published private(set) var oneTapImportEnabled = false
    /// Built-in plugin source (catalog) switch, shown under
    /// Manage Sources. Default on; disabling hides the Plugins
    /// category chip and drops plugin updates from the badge.
    @Published private(set) var pluginSourceEnabled = true
    private(set) var installRecords: [String: PluginInstallRecord] = [:]

    init() {
        oneTapImportEnabled =
            AppDefaults.store.bool(forKey: Self.oneTapKey)
        // Absent key = enabled (also old backups without the
        // field restore as enabled).
        pluginSourceEnabled =
            AppDefaults.store.object(forKey: Self.pluginSourceKey)
                as? Bool ?? true
        // Keep the embedded version markers referenced so the
        // linker does not strip them from the dylib.
        _ = PluginVersionMarker.embeddedVersion
        _ = PluginVersionMarker.embeddedBuild
        if let data = AppDefaults.store.data(forKey: Self.recordsKey),
           let decoded = try? JSONDecoder().decode(
               [String: PluginInstallRecord].self, from: data) {
            installRecords = decoded
        }
        ignoredPluginUpdates = Set(
            AppDefaults.store.stringArray(forKey: Self.ignoredKey) ?? [])
        runPendingDataCleanup()
    }

    /// Data paths must stay inside Documents and never point at
    /// LiveContainer/system folders. Applied both when parsing
    /// the catalog and again before deleting, so a tampered
    /// catalog or defaults entry cannot escape.
    static func isSafeDataPath(_ path: String) -> Bool {
        let blocked: Set<String> = [
            "Tweaks", "Applications", "Data", "SideStore",
            "SideStoreTranslator", "LCOrbit", "PluginBackups",
            "PluginImport.log",
        ]
        let parts = path.split(separator: "/",
                               omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"),
              !parts.isEmpty,
              let first = parts.first, !blocked.contains(String(first))
        else { return false }
        return parts.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    /// Declared data folders the user chose to clean up after
    /// uninstalling are recorded here and deleted on the next
    /// launch, when the plugin code is no longer loaded and
    /// cannot recreate them.
    private func runPendingDataCleanup() {
        guard let pending = AppDefaults.store.dictionary(
                forKey: Self.pendingCleanupKey) as? [String: String],
              !pending.isEmpty,
              let documents = FileManager.default.urls(
                for: .documentDirectory, in: .userDomainMask).first
        else { return }
        var cleaned: [String] = []
        for (path, pluginName) in pending
        where Self.isSafeDataPath(path) {
            let url = documents.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path),
               (try? FileManager.default.removeItem(at: url)) != nil {
                cleaned.append(pluginName)
            }
        }
        AppDefaults.store.removeObject(forKey: Self.pendingCleanupKey)
        AppDefaults.store.synchronize()
        if !cleaned.isEmpty {
            let names = Array(Set(cleaned)).sorted()
                .joined(separator: "、")
            cleanupNotice = L10n.t(
                "已清理 \(names) 的数据文件夹",
                "Cleaned up data folders for \(names)")
        }
    }

    func scheduleDataCleanup(for plugin: CatalogPlugin) {
        let paths = plugin.dataPaths.filter(Self.isSafeDataPath)
        guard !paths.isEmpty else { return }
        var pending = AppDefaults.store.dictionary(
            forKey: Self.pendingCleanupKey) as? [String: String] ?? [:]
        for path in paths { pending[path] = plugin.name }
        AppDefaults.store.set(pending, forKey: Self.pendingCleanupKey)
        // Must survive an immediate exit(0) from the dialog.
        AppDefaults.store.synchronize()
    }

    /// iOS has no restart-self API; exiting is the closest
    /// shortcut. State is flushed first so install records and
    /// pending cleanup survive.
    func exitNow() {
        AppDefaults.store.synchronize()
        exit(0)
    }

    var riskAcknowledged: Bool {
        AppDefaults.store.bool(forKey: Self.riskKey)
    }
    func acknowledgeRisk() {
        AppDefaults.store.set(true, forKey: Self.riskKey)
    }
    func setOneTapImportEnabled(_ enabled: Bool) {
        oneTapImportEnabled = enabled
        AppDefaults.store.set(enabled, forKey: Self.oneTapKey)
        // The enable warning covers the first-import risk
        // notice, so importing does not prompt a second time.
        if enabled { acknowledgeRisk() }
    }
    func setPluginSourceEnabled(_ enabled: Bool) {
        pluginSourceEnabled = enabled
        // Disabling the plugin source also turns one-tap import
        // off; re-enabling does not restore it (the risk warning
        // must be agreed to again).
        if !enabled && oneTapImportEnabled {
            setOneTapImportEnabled(false)
        }
        AppDefaults.store.set(enabled, forKey: Self.pluginSourceKey)
        // Recompute so the badge drops plugin updates at once.
        refreshInstallStates()
    }

    /// Upstream release notes cached per plugin id + version so
    /// the detail page shows them instantly instead of popping
    /// in after the GitHub API round-trip. A version change
    /// invalidates the entry.
    func cachedReleaseNotes(for plugin: CatalogPlugin) -> String? {
        guard let cache = AppDefaults.store.dictionary(
                forKey: Self.notesCacheKey) as? [String: [String: String]],
              let entry = cache[plugin.id],
              entry["version"] == plugin.approvedVersion,
              let text = entry["text"], !text.isEmpty else { return nil }
        return text
    }
    func cacheReleaseNotes(_ text: String, for plugin: CatalogPlugin) {
        var cache = AppDefaults.store.dictionary(
            forKey: Self.notesCacheKey) as? [String: [String: String]] ?? [:]
        cache[plugin.id] = ["version": plugin.approvedVersion,
                            "text": text]
        AppDefaults.store.set(cache, forKey: Self.notesCacheKey)
    }

    func installRecord(for id: String) -> PluginInstallRecord? {
        installRecords[id]
    }
    func saveInstallRecord(_ record: PluginInstallRecord, for id: String) {
        installRecords[id] = record
        persistRecords()
    }
    private func persistRecords() {
        if let data = try? JSONEncoder().encode(installRecords) {
            AppDefaults.store.set(data, forKey: Self.recordsKey)
        }
    }

    /// Other files in UIAddOns carrying this plugin's approved
    /// UUID under a different name (manual copies). Import backs
    /// them up so two copies never load together.
    func duplicateFiles(of plugin: CatalogPlugin) -> [URL] {
        guard let addOns = PluginPaths.addOns,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: addOns, includingPropertiesForKeys: nil) else {
            return []
        }
        let approved = Set(plugin.approvedUUIDs)
        return files.filter {
            $0.pathExtension == "dylib"
                && $0.lastPathComponent != plugin.installName
                && !MachOUUIDs.read(at: $0).isDisjoint(with: approved)
        }
    }

    /// Names of conflicting plugins that are currently installed
    /// (approved UUID match or same-name file present).
    func installedConflicts(of plugin: CatalogPlugin) -> [String] {
        plugin.conflicts.compactMap { id in
            guard let other = plugins.first(where: { $0.id == id }),
                  (installStates[id] ?? .notInstalled) != .notInstalled
            else { return nil }
            return other.name
        }
    }

    /// Delete the plugin file, mirror copies and install record.
    /// Returns true when something was removed.
    @discardableResult
    func uninstall(_ plugin: CatalogPlugin) -> Bool {
        var removed = false
        var targets = PluginPaths.mirrorURLs(for: plugin)
        if let url = PluginPaths.installURL(for: plugin) {
            targets.append(url)
        }
        if let record = installRecords[plugin.id] {
            targets.append(URL(fileURLWithPath: record.path))
        }
        for url in targets
        where FileManager.default.fileExists(atPath: url.path) {
            if (try? FileManager.default.removeItem(at: url)) != nil {
                removed = true
            }
        }
        if installRecords.removeValue(forKey: plugin.id) != nil {
            persistRecords()
            removed = true
        }
        // Data-folder cleanup is the user's choice, asked in
        // the post-uninstall dialog; nothing is scheduled here.
        refreshInstallStates()
        return removed
    }

    private var hasLoaded = false
    private var lastCatalogRefresh: Date?

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        // Cache first so the tab is never blank while fetching.
        if let cached = AppDefaults.store.data(forKey: Self.cacheKey),
           let parsed = Self.parse(cached), !parsed.isEmpty {
            plugins = parsed
            usingCache = true
            refreshInstallStates()
        }
        await refresh()
    }

    /// Automatic refresh on tab entry, throttled to once per
    /// 10 minutes. Force-bypasses the CDN cache like a manual
    /// refresh so newly recorded catalog entries appear
    /// without waiting for the CDN TTL.
    func refreshIfStale() async {
        guard pluginSourceEnabled else { return }
        if let last = lastCatalogRefresh,
           Date().timeIntervalSince(last) < 10 * 60 { return }
        await refresh(force: true)
    }

    /// Manual refresh bypasses both the local cache and the
    /// raw.githubusercontent CDN cache (max-age ~5 min), which
    /// reloadIgnoringLocalCacheData alone does not defeat: a
    /// timestamp query makes the CDN treat it as a new URL.
    /// Automatic loads keep the plain URL. On failure the
    /// previous list stays and usingCache shows the notice.
    func refresh(force: Bool = false) async {
        isLoading = true
        defer { isLoading = false }
        do {
            var url = Self.catalogURL
            if force {
                var comps = URLComponents(url: url,
                                          resolvingAgainstBaseURL: false)
                comps?.queryItems = [URLQueryItem(
                    name: "t",
                    value: String(Int(Date().timeIntervalSince1970)))]
                if let bust = comps?.url { url = bust }
            }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if force {
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            }
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let parsed = Self.parse(data) else {
                loadFailed = plugins.isEmpty
                usingCache = !plugins.isEmpty
                return
            }
            plugins = parsed
            lastCatalogRefresh = Date()
            usingCache = false
            loadFailed = false
            AppDefaults.store.set(data, forKey: Self.cacheKey)
            refreshInstallStates()
        } catch is CancellationError {
            // SwiftUI cancels the .refreshable task when the
            // view re-renders (isLoading flips); that is not a
            // network failure and must not flag the cache.
            return
        } catch {
            loadFailed = plugins.isEmpty
            usingCache = !plugins.isEmpty
        }
    }

    /// Tolerant parsing: entries missing required fields are skipped,
    /// never crash the tab. Unknown schema versions are rejected so
    /// a future format change shows the error state instead of
    /// silently misreading entries.
    static func parse(_ data: Data) -> [CatalogPlugin]? {
        guard let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let schema = root["schemaVersion"] as? Int, schema == 1,
              let rawPlugins = root["plugins"] as? [[String: Any]] else {
            return nil
        }
        return rawPlugins.compactMap { raw in
            guard let id = raw["id"] as? String, !id.isEmpty,
                  let name = raw["name"] as? String, !name.isEmpty,
                  let author = raw["author"] as? String,
                  let repo = raw["repo"] as? String,
                  let placement = raw["placement"] as? String,
                  let installName = raw["installName"] as? String,
                  installName.hasSuffix(".dylib"),
                  !installName.contains("/"),
                  let approved = raw["approved"] as? [String: Any],
                  let version = approved["version"] as? String,
                  !version.isEmpty else {
                return nil
            }
            let description = raw["description"] as? [String: Any]
            let uuids = (approved["uuids"] as? [String: Any])?
                .values.compactMap { $0 as? String } ?? []
            return CatalogPlugin(
                id: id,
                name: name,
                author: author,
                repo: repo,
                descriptionZh: description?["zh"] as? String,
                descriptionEn: description?["en"] as? String,
                category: raw["category"] as? String,
                placement: placement,
                installName: installName,
                license: raw["license"] as? String,
                sourceAvailable: raw["sourceAvailable"] as? Bool ?? false,
                selfMade: raw["selfMade"] as? Bool ?? false,
                conflicts: raw["conflicts"] as? [String] ?? [],
                overlaps: raw["overlaps"] as? [String] ?? [],
                status: raw["status"] as? String ?? "active",
                approvedVersion: version,
                approvedBuild: (approved["build"] as? Int)
                    ?? (approved["build"] as? String).flatMap(Int.init),
                approvedPublishedAt: approved["publishedAt"] as? String,
                approvedUUIDs: uuids.map { $0.uppercased() },
                approvedAssetURL: (approved["assetURL"] as? String)
                    .flatMap(URL.init(string:)),
                approvedSHA256: approved["sha256"] as? String,
                dataPaths: (raw["dataPaths"] as? [String] ?? [])
                    .filter(PluginCatalogStore.isSafeDataPath),
                stars: raw["stars"] as? Int,
                size: (raw["size"] as? Int).flatMap { $0 > 0 ? $0 : nil })
        }
    }

    /// Match installed dylibs in Tweaks/UIAddOns by Mach-O LC_UUID
    /// (signing does not change it). A same-name file whose UUID
    /// does not match the approved record is a local install of an
    /// unknown version — never guess the version.
    func refreshInstallStates() {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first
        let addOns = documents?.appendingPathComponent("Tweaks/UIAddOns")
        var uuidsByFileName: [String: Set<String>] = [:]
        var urlByFileName: [String: URL] = [:]
        if let addOns,
           let files = try? FileManager.default.contentsOfDirectory(
               at: addOns, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "dylib" {
                uuidsByFileName[file.lastPathComponent] =
                    cachedUUIDs(file)
                urlByFileName[file.lastPathComponent] = file
            }
        }
        var states: [String: PluginInstallState] = [:]
        for plugin in plugins {
            guard let fileUUIDs = uuidsByFileName[plugin.installName] else {
                states[plugin.id] = .notInstalled
                continue
            }
            let approved = Set(plugin.approvedUUIDs)
            if !fileUUIDs.isDisjoint(with: approved) {
                states[plugin.id] =
                    .installedApproved(version: plugin.approvedVersion)
            } else if let url = urlByFileName[plugin.installName],
                      let marker = cachedMarker(url) {
                // Marker is display-only; badge/update logic
                // below still relies on install records.
                states[plugin.id] = .installedMarked(
                    version: marker.version, build: marker.build)
            } else {
                states[plugin.id] = .installedUnknownVersion
            }
        }
        installStates = states
        // Badge shares hasUpdate with dots/pinning/filter/ignore
        // so every surface agrees.
        pluginUpdateCount = plugins.filter { hasUpdate($0) }.count
    }

    func name(forPluginID id: String) -> String {
        plugins.first { $0.id == id }?.name ?? id
    }

    // MARK: Plugin update ignoring (shared menu with IPA side)

    /// Raw update check, ignoring the ignore list. A known
    /// installed version (marker or import record) prompts
    /// only when the catalog moved past it — same version
    /// with no comparable build never prompts, even when the
    /// UUID differs (e.g. a test build of the same version).
    /// A truly unknown version (no UUID match, no marker, no
    /// record) still prompts that a catalog version exists.
    func hasRawUpdate(_ plugin: CatalogPlugin) -> Bool {
        guard pluginSourceEnabled,
              let state = installStates[plugin.id],
              state != .notInstalled else { return false }
        switch state {
        case .installedUnknownVersion:
            guard let record = installRecords[plugin.id]
            else { return true }
            return isNewer(plugin, thanVersion: record.version,
                           build: record.build)
        case .installedApproved:
            return false
        case .installedMarked(let version, let build):
            return isNewer(plugin, thanVersion: version,
                           build: build.flatMap(Int.init))
        case .notInstalled:
            return false
        }
    }

    /// Catalog newer than an installed version/build pair:
    /// version first; equal versions compare build only when
    /// both sides carry one.
    private func isNewer(_ plugin: CatalogPlugin,
                         thanVersion version: String,
                         build: Int?) -> Bool {
        switch VersionComparator.compare(plugin.approvedVersion,
                                         version) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame:
            guard let catalogBuild = plugin.approvedBuild,
                  let build else { return false }
            return catalogBuild > build
        }
    }

    /// Installed version for the IPA-style update label
    /// ("Update X -> Y"), build included when known and > 0;
    /// nil when unknown.
    func installedVersionText(_ plugin: CatalogPlugin) -> String? {
        func text(_ version: String, _ build: Int?) -> String {
            if let build, build > 0 { return "\(version) (\(build))" }
            return version
        }
        switch installStates[plugin.id] {
        case .installedApproved(let version):
            return text(version, plugin.approvedBuild)
        case .installedMarked(let version, let build):
            return text(version, build.flatMap(Int.init))
        default:
            guard let record = installRecords[plugin.id]
            else { return nil }
            return text(record.version, record.build)
        }
    }

    /// Ignore key includes build so ignoring build 3 does not
    /// suppress a later build 4 of the same version.
    private func ignoreKey(_ plugin: CatalogPlugin) -> String {
        "\(plugin.id)|\(plugin.approvedVersion)|\(plugin.approvedBuild.map(String.init) ?? "")"
    }

    func isUpdateIgnored(_ plugin: CatalogPlugin) -> Bool {
        ignoredPluginUpdates.contains(ignoreKey(plugin))
    }

    /// Update available and not ignored by the user.
    func hasUpdate(_ plugin: CatalogPlugin) -> Bool {
        hasRawUpdate(plugin) && !isUpdateIgnored(plugin)
    }

    func ignoreUpdate(_ plugin: CatalogPlugin) {
        ignoredPluginUpdates.insert(ignoreKey(plugin))
        persistIgnored()
    }

    func unignoreUpdate(_ plugin: CatalogPlugin) {
        ignoredPluginUpdates.remove(ignoreKey(plugin))
        persistIgnored()
    }

    func ignoreAllPluginUpdates() {
        for plugin in plugins where hasRawUpdate(plugin) {
            ignoredPluginUpdates.insert(ignoreKey(plugin))
        }
        persistIgnored()
    }

    func clearAllIgnoredPluginUpdates() {
        guard !ignoredPluginUpdates.isEmpty else { return }
        ignoredPluginUpdates = []
        persistIgnored()
    }

    private func persistIgnored() {
        AppDefaults.store.set(Array(ignoredPluginUpdates).sorted(),
                              forKey: Self.ignoredKey)
        refreshInstallStates()
    }
}

/// Minimal Mach-O LC_UUID reader (thin + fat, 64-bit slices).
enum MachOUUIDs {
    static func read(at url: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: url,
                                   options: [.mappedIfSafe]) else {
            return []
        }
        var uuids: Set<String> = []
        func u32(_ offset: Int, bigEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let bytes = [UInt8](data[offset..<offset + 4])
            let value = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return bigEndian ? value : value.byteSwapped
        }
        func sliceUUIDs(at base: Int) {
            // MH_MAGIC_64 (little-endian on disk: cf fa ed fe).
            guard base + 32 <= data.count,
                  data[base] == 0xcf, data[base + 1] == 0xfa,
                  data[base + 2] == 0xed, data[base + 3] == 0xfe,
                  let ncmds = u32(base + 16, bigEndian: false) else {
                return
            }
            var offset = base + 32
            for _ in 0..<min(ncmds, 512) {
                guard let cmd = u32(offset, bigEndian: false),
                      let cmdSize = u32(offset + 4, bigEndian: false),
                      cmdSize >= 8 else { return }
                if cmd == 0x1b, cmdSize >= 24, offset + 24 <= data.count {
                    let hex = data[offset + 8..<offset + 24]
                        .map { String(format: "%02X", $0) }.joined()
                    uuids.insert(hex)
                }
                offset += Int(cmdSize)
            }
        }
        guard data.count >= 8 else { return [] }
        // FAT_MAGIC (ca fe ba be, big-endian header) or thin.
        if data[0] == 0xca, data[1] == 0xfe,
           data[2] == 0xba, data[3] == 0xbe {
            guard let count = u32(4, bigEndian: true) else { return [] }
            for index in 0..<min(Int(count), 16) {
                let entry = 8 + index * 20
                if let offset = u32(entry + 8, bigEndian: true) {
                    sliceUUIDs(at: Int(offset))
                }
            }
        } else {
            sliceUUIDs(at: 0)
        }
        return uuids
    }
}

extension MachOUUIDs {
    /// True when the file is a Mach-O dylib (thin or fat with a
    /// dylib slice): MH_DYLIB filetype at offset 12 of a slice.
    static func isDylib(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url,
                                   options: [.mappedIfSafe]),
              data.count >= 32 else { return false }
        func sliceIsDylib(_ base: Int) -> Bool {
            guard base + 32 <= data.count,
                  data[base] == 0xcf, data[base + 1] == 0xfa,
                  data[base + 2] == 0xed, data[base + 3] == 0xfe
            else { return false }
            let filetype = UInt32(data[base + 12])
                | UInt32(data[base + 13]) << 8
                | UInt32(data[base + 14]) << 16
                | UInt32(data[base + 15]) << 24
            return filetype == 6 // MH_DYLIB
        }
        if data[0] == 0xca, data[1] == 0xfe,
           data[2] == 0xba, data[3] == 0xbe {
            let count = Int(data[7])
            for index in 0..<min(count, 16) {
                let entry = 8 + index * 20
                guard entry + 12 <= data.count else { return false }
                let offset = Int(data[entry + 8]) << 24
                    | Int(data[entry + 9]) << 16
                    | Int(data[entry + 10]) << 8
                    | Int(data[entry + 11])
                if sliceIsDylib(offset) { return true }
            }
            return false
        }
        return sliceIsDylib(0)
    }
}

struct PluginCatalogView: View {
    @ObservedObject var store: PluginCatalogStore
    let searchText: String
    let sortOrder: EntrySortOrder
    let onlyUpdates: Bool
    let onOpen: (CatalogPlugin) -> Void

    private var visible: [CatalogPlugin] {
        let query = searchText.lowercased()
        let searched = query.isEmpty ? store.plugins
            : store.plugins.filter { plugin in
                (plugin.name + " " + plugin.author + " "
                    + (plugin.localizedDescription ?? ""))
                    .lowercased().contains(query)
            }
        let filtered = onlyUpdates
            ? searched.filter { store.hasUpdate($0) } : searched
        // Apply the shared sort order, then pin plugins with
        // an available (non-ignored) update to the top.
        let sorted: [CatalogPlugin]
        switch sortOrder {
        case .stars:
            sorted = filtered.sorted {
                ($0.stars ?? -1) > ($1.stars ?? -1)
            }
        case .size:
            // Largest first, matching the IPA size sort;
            // entries without a catalog size go last.
            sorted = filtered.sorted {
                ($0.size ?? -1) > ($1.size ?? -1)
            }
        case .name:
            sorted = filtered.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name)
                    == .orderedAscending
            }
        case .recentlyUpdated:
            sorted = filtered.sorted {
                ($0.approvedPublishedAt ?? "")
                    > ($1.approvedPublishedAt ?? "")
            }
        }
        return sorted.filter { store.hasUpdate($0) }
            + sorted.filter { !store.hasUpdate($0) }
    }

    var body: some View {
        Group {
            if store.plugins.isEmpty && store.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.t("正在读取插件目录…", "Loading plugin catalog…"))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.plugins.isEmpty && store.loadFailed {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle).foregroundStyle(.secondary)
                    Text(L10n.t("插件目录读取失败", "Couldn't Load Plugin Catalog"))
                        .font(.headline)
                    Text(L10n.t("网络不可用且没有本地缓存。检查网络后重试。",
                                "No network and no local cache. Check your connection and retry."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L10n.t("重试", "Retry")) {
                        Task { await store.refresh(force: true) }
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle).foregroundStyle(.secondary)
                    Text(L10n.t("没有符合条件的插件", "No Matching Plugins"))
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(visible) { plugin in
                            PluginCard(
                                plugin: plugin,
                                state: store.installStates[plugin.id]
                                    ?? .notInstalled,
                                hasUpdate: store.hasUpdate(plugin),
                                updateIgnored: store.hasRawUpdate(plugin)
                                    && store.isUpdateIgnored(plugin),
                                installedVersion:
                                    store.installedVersionText(plugin)) {
                                onOpen(plugin)
                            }
                            .contextMenu {
                                // Same long-press ignore as IPA cards.
                                if store.hasRawUpdate(plugin) {
                                    if store.isUpdateIgnored(plugin) {
                                        Button {
                                            store.unignoreUpdate(plugin)
                                        } label: {
                                            Label(L10n.t("取消忽略此版本", "Unignore This Version"),
                                                  systemImage: "bell")
                                        }
                                    } else {
                                        Button {
                                            store.ignoreUpdate(plugin)
                                        } label: {
                                            Label(L10n.t("忽略此版本", "Ignore This Version"),
                                                  systemImage: "bell.slash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .refreshable {
                    // Unstructured task: .refreshable cancels its
                    // own task on re-render, which aborted the
                    // fetch and showed the cache notice.
                    await Task { await store.refresh(force: true) }.value
                }
                .overlay(alignment: .bottom) {
                    if store.usingCache {
                        Text(L10n.t("目录更新失败，显示本地缓存",
                                    "Catalog update failed — showing cache"))
                            .font(.caption)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.thinMaterial, in: Capsule())
                            .padding(.bottom, 8)
                    }
                }
            }
        }
        .task { await store.loadIfNeeded() }
    }
}


/// Unified default plugin icon (candidate A, chosen by John):
/// LiveContainer-style blue container ring with a puzzle piece.
/// Embedded base64 PNG (192px) — no resource bundle in a dylib.
struct PluginDefaultIcon: View {
    var size: CGFloat = 64
    private static let image: UIImage? = {
        let base64 = [
            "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",
        ].joined()
        guard let data = Data(base64Encoded: base64) else { return nil }
        return UIImage(data: data)
    }()
    var body: some View {
        Group {
            if let image = Self.image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "puzzlepiece.extension")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .overlay(RoundedRectangle(cornerRadius: size * 0.22)
            .stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}


/// GitHub star counts, shared by plugin and IPA cards.
/// Client-side fetch with a 7-day cache (IPA entries;
/// plugin stars come from catalog.json, see CatalogPlugin.stars) (AppDefaults), deduped
/// in-flight requests, at most 4 concurrent, and a session
/// stop on rate limiting (unauthenticated API: 60/hour/IP).
/// Chosen over baking stars into catalog.json: no workflow
/// change needed and the same cache serves IPA entries whose
/// repo is parsed from their GitHub download URL.
@MainActor
final class RepoStars: ObservableObject {
    static let shared = RepoStars()
    @Published private(set) var stars: [String: Int] = [:]
    private var fetchedAt: [String: Date] = [:]
    private var inFlight: Set<String> = []
    private var queue: [String] = []
    private var rateLimited = false
    private static let cacheKey = "RepoStarsCache"
    private static let ttl: TimeInterval = 7 * 24 * 3600

    init() {
        if let cache = AppDefaults.store.dictionary(
                forKey: Self.cacheKey) as? [String: [String: Double]] {
            for (repo, entry) in cache {
                if let count = entry["stars"], let at = entry["at"] {
                    stars[repo] = Int(count)
                    fetchedAt[repo] = Date(timeIntervalSince1970: at)
                }
            }
        }
    }

    /// "owner/repo" from a GitHub URL (release asset, repo page);
    /// nil for non-GitHub links.
    static func repo(from url: URL?) -> String? {
        guard let url, url.host == "github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2 else { return nil }
        return "\(parts[0])/\(parts[1])"
    }

    /// GitHub's starred yellow (#E3B341).
    static let starColor = Color(red: 0.890, green: 0.702,
                                 blue: 0.255)

    static func format(_ count: Int) -> String {
        if count >= 1000 {
            let value = Double(count) / 1000
            return String(format: "%.1fk", value)
                .replacingOccurrences(of: ".0k", with: "k")
        }
        return "\(count)"
    }

    func request(_ repo: String?) {
        guard let repo, !rateLimited,
              !inFlight.contains(repo), !queue.contains(repo)
        else { return }
        if let at = fetchedAt[repo],
           Date().timeIntervalSince(at) < Self.ttl { return }
        queue.append(repo)
        pump()
    }

    private func pump() {
        while inFlight.count < 4, !queue.isEmpty {
            let repo = queue.removeFirst()
            inFlight.insert(repo)
            Task { await fetch(repo) }
        }
    }

    private func fetch(_ repo: String) async {
        defer {
            inFlight.remove(repo)
            pump()
        }
        guard let url = URL(
            string: "https://api.github.com/repos/\(repo)")
        else { return }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json",
                         forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared
                .data(for: request),
              let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 403 || http.statusCode == 429 {
            rateLimited = true
            queue.removeAll()
            return
        }
        guard http.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(
                  with: data) as? [String: Any],
              let count = object["stargazers_count"] as? Int
        else { return }
        stars[repo] = count
        fetchedAt[repo] = Date()
        persist()
    }

    private func persist() {
        var cache: [String: [String: Double]] = [:]
        for (repo, count) in stars {
            cache[repo] = [
                "stars": Double(count),
                "at": fetchedAt[repo]?.timeIntervalSince1970 ?? 0,
            ]
        }
        AppDefaults.store.set(cache, forKey: Self.cacheKey)
    }
}

struct PluginCard: View {
    @ObservedObject private var repoStars = RepoStars.shared
    let plugin: CatalogPlugin
    let state: PluginInstallState
    var hasUpdate = false
    var updateIgnored = false
    var installedVersion: String?
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                PluginDefaultIcon()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(plugin.name)
                            .font(.headline)
                            .lineLimit(1)
                        if plugin.selfMade {
                            Text(L10n.t("作者自制", "By the author"))
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(red: 0.145, green: 0.569,
                                                  blue: 1),
                                            in: Capsule())
                        }
                    }
                    Text(plugin.author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    Text("v\(plugin.approvedVersion)")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12),
                                    in: Capsule())
                    if let count = plugin.stars
                        ?? repoStars.stars[plugin.repo] {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(RepoStars.starColor)
                            Text(RepoStars.format(count))
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                .onAppear { repoStars.request(plugin.repo) }
            }
            if let description = plugin.localizedDescription {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // IPA-style update capsule (AppCard): orange when an
            // update is available, grey when ignored.
            if updateIgnored {
                Label(L10n.t("已忽略 v\(plugin.approvedVersionText) 更新",
                             "Ignored v\(plugin.approvedVersionText)"),
                      systemImage: "bell.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12),
                                in: Capsule())
            } else if hasUpdate {
                Label(updateLabelText,
                      systemImage: "arrow.up.circle.fill")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.15),
                                in: Capsule())
            }
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 4) {
                    Text(plugin.placementLabel)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(red: 0.145, green: 0.569,
                                               blue: 1))
                    if plugin.status == "display-only" {
                        Text("· " + L10n.t("只展示", "Display only"))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .lineLimit(1)
                Spacer(minLength: 8)
                Text(hasUpdate
                     ? L10n.t("更新", "Update") : state.label)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(hasUpdate ? Color.orange
                        : state == .notInstalled
                        ? Color(red: 0.145, green: 0.569, blue: 1)
                        : Color.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(hasUpdate
                        ? Color.orange.opacity(0.18)
                        : Color.secondary.opacity(0.12),
                                in: Capsule())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture { onOpen() }
    }

    private var updateLabelText: String {
        if let installedVersion {
            return L10n.t(
                "可更新 \(installedVersion) → \(plugin.approvedVersionText)",
                "Update \(installedVersion) → \(plugin.approvedVersionText)")
        }
        return L10n.t("可更新 · 本地版本未知",
                      "Update available · local version unknown")
    }

    // Same gradient tint as AppCard: orange with an update,
    // blue otherwise.
    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 20)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .fill(LinearGradient(
                        colors: [tintColor.opacity(0.07), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing)))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.04),
                    radius: 8, x: 0, y: 2)
    }

    private var tintColor: Color {
        hasUpdate ? .orange : Color(red: 0.145, green: 0.569, blue: 1)
    }
}

struct PluginDetailView: View {
    @ObservedObject var store: PluginCatalogStore
    @ObservedObject private var repoStars = RepoStars.shared
    let plugin: CatalogPlugin
    @Environment(\.openURL) private var openURL
    @StateObject private var importer = PluginImportController()
    @State private var releaseNotes: String?
    @State private var notesResolved = false
    @State private var showingOverwrite = false
    @State private var showingUninstall = false
    @State private var showingDone = false
    @State private var showingUninstalled = false
    @State private var showingUninstallExit = false
    @State private var alertMessage: String?
    @State private var importLogText: String?

    private var canImport: Bool {
        plugin.placement == "uiaddons" && plugin.status == "active"
            && plugin.approvedAssetURL != nil
            && plugin.approvedSHA256 != nil
    }
    private var isSelf: Bool {
        plugin.id == "sources-plus"
            || plugin.installName == "LCSourcesPlus.dylib"
    }

    private var state: PluginInstallState {
        store.installStates[plugin.id] ?? .notInstalled
    }

    // Layout mirrors AppDetailView (header, chips, buttons,
    // sections) so plugin and app details read as one product.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                chipsRow
                actionSection
                warnings
                if let description = plugin.localizedDescription {
                    section(L10n.t("简介", "About")) {
                        Text(description)
                            .font(.body)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                    }
                }
                // Shown regardless of the one-tap import switch.
                // Same component as the app detail page, so
                // collapse behaviour and Markdown rendering match.
                if let releaseNotes, !releaseNotes.isEmpty {
                    section(L10n.t("发布说明 · v\(plugin.approvedVersion)",
                                   "What's New · v\(plugin.approvedVersion)")) {
                        ReleaseNotesText(text: releaseNotes)
                    }
                } else if !notesResolved, plugin.releaseTag != nil {
                    // Placeholder while the first (uncached) fetch
                    // runs, so the section does not pop in and
                    // shove the content below it.
                    section(L10n.t("发布说明 · v\(plugin.approvedVersion)",
                                   "What's New · v\(plugin.approvedVersion)")) {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(L10n.t("正在读取发布说明…",
                                        "Loading release notes…"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 72,
                               alignment: .leading)
                        .padding(14)
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                section(L10n.t("信息", "Information")) {
                    VStack(spacing: 0) {
                        infoRow(L10n.t("已安装", "Installed"), state.label)
                        infoRow(L10n.t("目录版本", "Catalog Version"),
                                "v\(plugin.approvedVersion)")
                        if let published = plugin.approvedPublishedAt {
                            infoRow(L10n.t("发布日期", "Release Date"),
                                    String(published.prefix(10)))
                        }
                        infoRow(L10n.t("安装位置", "Placement"),
                                plugin.placementLabel)
                        infoRow(L10n.t("生效方式", "Activation"),
                                plugin.activationText)
                        infoRow(L10n.t("许可证", "License"),
                                plugin.license
                                    ?? L10n.t("无许可证", "No license"))
                        infoRow(L10n.t("源码", "Source"),
                                plugin.sourceAvailable
                                    ? L10n.t("有源码", "Source available")
                                    : L10n.t("无源码", "No source"))
                        HStack(alignment: .top) {
                            Text(L10n.t("仓库", "Repository"))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(plugin.repo) {
                                if let url = URL(
                                    string: "https://github.com/\(plugin.repo)") {
                                    openURL(url)
                                }
                            }
                            .multilineTextAlignment(.trailing)
                        }
                        .font(.subheadline)
                        .padding(.vertical, 7)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 16))
                }

                Text(L10n.t("目录只收录不转存，插件由作者上游发布；目录记录仅为来源与资产核对，不构成安全保证，也不代表逐版真机测试，是否安装请自行判断。\n\n崩溃自救：\(PluginPaths.rescueText)",
                            "The catalog only lists plugins; binaries come from the author's upstream releases. Catalog records cover source and asset checks only; they are not a safety guarantee and do not mean each version was device-tested. Decide for yourself whether to install.\n\nCrash rescue: \(PluginPaths.rescueText)"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if let log = PluginImportLog.read(), !log.isEmpty {
                    Button(L10n.t("查看上次导入日志", "View Last Import Log")) {
                        importLogText = log
                    }
                    .font(.footnote)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(plugin.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: plugin.id) {
            await loadReleaseNotes()
        }
        .onChange(of: importer.phase) { phase in
            switch phase {
            case .done: showingDone = true
            case .failed(let message): alertMessage = message
            default: break
            }
        }
        .alert(L10n.t("覆盖本地安装？", "Overwrite Local Install?"),
               isPresented: $showingOverwrite) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("覆盖导入", "Overwrite")) { proceedImport() }
        } message: {
            Text(L10n.t("本地已有同名插件（可能是手动拷入的，版本与目录记录不同或未知）。导入 v\(plugin.approvedVersion) 会先把旧文件备份到 Documents/PluginBackups/ 再覆盖。",
                        "A same-name plugin is already installed (possibly copied manually; its version differs from the catalog record or is unknown). Importing v\(plugin.approvedVersion) backs the old file up to Documents/PluginBackups/ first."))
        }
        .alert(isSelf ? L10n.t("卸载源+ 自己？", "Uninstall Sources+ Itself?")
                      : L10n.t("卸载插件？", "Uninstall Plugin?"),
               isPresented: $showingUninstall) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("卸载", "Uninstall"), role: .destructive) {
                store.uninstall(plugin)
                if plugin.dataPaths.isEmpty {
                    showingUninstallExit = true
                } else {
                    showingUninstalled = true
                }
            }
        } message: {
            Text(isSelf
                ? L10n.t("删除源+ 的插件文件后，彻底重启 LiveContainer 后「插件」分类会随之消失，源+ 标签页也不再出现。需要时可手动重新导入 dylib。",
                         "After deleting Sources+'s own plugin file and fully restarting LiveContainer, the Plugins category and the Sources+ tab will disappear. You can re-import the dylib manually later.")
                : L10n.t("将删除 \(plugin.installName) 及镜像副本和安装记录。正在运行的插件无法热卸载，彻底重启 LiveContainer 后才真正消失。",
                         "This deletes \(plugin.installName), any mirror copies and the install record. A running plugin cannot be hot-unloaded; fully restart LiveContainer for it to disappear.")
                + (plugin.dataPaths.isEmpty ? "" : L10n.t(
                    "\n\n卸载后会询问是否清理它的数据文件夹：\n"
                        + plugin.dataPaths
                            .map { "Documents/\($0)" }
                            .joined(separator: "\n"),
                    "\n\nAfter uninstalling you will be asked whether to clean up its data folders:\n"
                        + plugin.dataPaths
                            .map { "Documents/\($0)" }
                            .joined(separator: "\n"))))
        }
        .alert(L10n.t("导入完成", "Import Complete"),
               isPresented: $showingDone) {
            Button(L10n.t("立即退出", "Exit Now")) { store.exitNow() }
            Button(L10n.t("稍后", "Later"), role: .cancel) {}
        } message: {
            Text(L10n.t("已导入 \(plugin.name) v\(plugin.approvedVersion)。退出后重新打开 LiveContainer 生效。\n\n\(PluginPaths.rescueText)",
                        "Imported \(plugin.name) v\(plugin.approvedVersion). Exit and reopen LiveContainer to activate it.\n\n\(PluginPaths.rescueText)"))
        }
        .alert(L10n.t("已卸载，清理数据文件夹？",
                      "Uninstalled. Clean Up Data Folders?"),
               isPresented: $showingUninstalled) {
            Button(L10n.t("清理数据文件夹", "Clean Up Data"),
                   role: .destructive) {
                store.scheduleDataCleanup(for: plugin)
                showUninstallExit()
            }
            Button(L10n.t("保留数据", "Keep Data"),
                   role: .cancel) { showUninstallExit() }
        } message: {
            Text(L10n.t("插件文件已删除。它的数据文件夹还在：\n"
                        + plugin.dataPaths
                            .map { "Documents/\($0)" }
                            .joined(separator: "\n")
                        + "\n\n清理将在下次启动时删除这些文件夹，插件的配置、日志和下载内容（如三合一的 downloads）会永久删除、不可恢复，重装后需重新配置。保留则重装可恢复原配置，但会残留占用空间。",
                        "The plugin file is deleted. Its data folders remain:\n"
                        + plugin.dataPaths
                            .map { "Documents/\($0)" }
                            .joined(separator: "\n")
                        + "\n\nCleaning up deletes these folders on next launch. Settings, logs and downloaded content (such as SanHeYi's downloads) will be permanently deleted and cannot be recovered; reinstalling would need fresh setup. Keeping them lets a reinstall restore your setup, but they take up space."))
        }
        .alert(L10n.t("已卸载", "Uninstalled"),
               isPresented: $showingUninstallExit) {
            Button(L10n.t("立即退出", "Exit Now")) { store.exitNow() }
            Button(L10n.t("稍后", "Later"), role: .cancel) {}
        } message: {
            Text(L10n.t("文件已删除，退出后重新打开 LiveContainer 真正消失。",
                        "Files deleted. Exit and reopen LiveContainer for the plugin to disappear."))
        }
        .alert(L10n.t("上次导入日志", "Last Import Log"),
               isPresented: Binding(get: { importLogText != nil },
                                    set: { if !$0 { importLogText = nil } })) {
            Button(L10n.t("复制", "Copy")) {
                UIPasteboard.general.string = importLogText
                importLogText = nil
            }
            Button(L10n.t("好", "OK"), role: .cancel) {
                importLogText = nil
            }
        } message: {
            Text(importLogText ?? "")
        }
        .alert(L10n.t("导入失败", "Import Failed"),
               isPresented: Binding(get: { alertMessage != nil },
                                    set: { if !$0 { alertMessage = nil } })) {
            Button(L10n.t("好", "OK"), role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }


    /// Chain to the exit dialog after the cleanup choice;
    /// delayed so the first alert finishes dismissing.
    private func showUninstallExit() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            showingUninstallExit = true
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            PluginDefaultIcon(size: 88)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Button(plugin.author) {
                        if let url = URL(
                            string: "https://github.com/\(plugin.repo)") {
                            openURL(url)
                        }
                    }
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(
                        Color(red: 0.145, green: 0.569, blue: 1))
                    .lineLimit(1)
                    if plugin.selfMade {
                        Text(L10n.t("作者自制", "By the author"))
                            .font(.caption2)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(red: 0.145, green: 0.569,
                                              blue: 1),
                                        in: Capsule())
                    }
                }
                Text(plugin.name)
                    .font(.largeTitle)
                    .fontWeight(.bold)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                if let description = plugin.localizedDescription {
                    Text(description)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                if store.hasUpdate(plugin) {
                    Label(detailUpdateText,
                          systemImage: "arrow.up.circle.fill")
                        .font(.caption)
                        .fontWeight(.bold)
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                }
            }
            .onAppear { repoStars.request(plugin.repo) }
            Spacer(minLength: 0)
        }
    }

    private var detailUpdateText: String {
        if let installed = store.installedVersionText(plugin) {
            return L10n.t(
                "可更新 \(installed) → \(plugin.approvedVersionText)",
                "Update \(installed) → \(plugin.approvedVersionText)")
        }
        return L10n.t("可更新 · 本地版本未知",
                      "Update available · local version unknown")
    }

    private var chipsRow: some View {
        var chips: [(text: String, isAccent: Bool)] = [
            (L10n.t("插件", "Plugin"), true),
            ("v\(plugin.approvedVersion)", false),
            (plugin.placementLabel, false),
            (plugin.license ?? L10n.t("无许可证", "No license"), false),
            (plugin.sourceAvailable
                ? L10n.t("有源码", "Source available")
                : L10n.t("无源码", "No source"), false),
        ]
        if let count = plugin.stars ?? repoStars.stars[plugin.repo] {
            chips.append(("★ " + RepoStars.format(count), false))
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                    HStack(spacing: 4) {
                        if chip.text.hasPrefix("★ ") {
                            Image(systemName: "star.fill")
                                .foregroundStyle(RepoStars.starColor)
                            Text(String(chip.text.dropFirst(2)))
                        } else {
                            Text(chip.text)
                        }
                    }
                        .font(.subheadline)
                        .fontWeight(chip.isAccent ? .semibold : .medium)
                        .foregroundStyle(chip.isAccent
                            ? Color(red: 0.145, green: 0.569, blue: 1)
                            : Color.primary.opacity(0.75))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(chip.isAccent
                            ? Color(red: 0.145, green: 0.569, blue: 1)
                                .opacity(0.12)
                            : Color.secondary.opacity(0.12),
                            in: Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private var warnings: some View {
        if !plugin.conflicts.isEmpty {
            warningRow(
                icon: "exclamationmark.triangle.fill",
                color: .red,
                text: L10n.t(
                    "与 \(plugin.conflicts.map { store.name(forPluginID: $0) }.joined(separator: "、")) 冲突，不能同装。",
                    "Conflicts with \(plugin.conflicts.map { store.name(forPluginID: $0) }.joined(separator: ", ")); do not install together."))
        }
        if !plugin.overlaps.isEmpty {
            warningRow(
                icon: "info.circle.fill",
                color: .orange,
                text: L10n.t(
                    "与 \(plugin.overlaps.map { store.name(forPluginID: $0) }.joined(separator: "、")) 功能重叠。",
                    "Overlaps in features with \(plugin.overlaps.map { store.name(forPluginID: $0) }.joined(separator: ", "))."))
        }
        if plugin.status == "display-only" {
            warningRow(
                icon: "eye.fill",
                color: .secondary,
                text: L10n.t("只展示：暂不支持一键导入，请到仓库手动安装。",
                             "Display only: one-tap import is not supported yet; install manually from the repository."))
        }
    }

    private func section<Content: View>(
        _ title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3).fontWeight(.bold)
            content()
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Divider() }
    }

    /// Buttons follow AppDetailView's install row: a wide
    /// primary button plus a narrower secondary button.
    @ViewBuilder
    private var actionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if importer.isBusy {
                busyRow
            } else {
                HStack(spacing: 10) {
                    primaryButton
                    if state != .notInstalled {
                        Button {
                            showingUninstall = true
                        } label: {
                            Text(L10n.t("卸载", "Uninstall"))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 13)
                                .background(Color.secondary.opacity(0.12),
                                            in: RoundedRectangle(
                                                cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if !store.oneTapImportEnabled {
                    Text(L10n.t("一键导入未开启（高级选项中可开启）。请在上游 Release 手动下载后，到 LiveContainer 模块页导入并签名。",
                                "One-tap import is off (enable it in Advanced). Download manually from the upstream Release, then import and sign it in LiveContainer's Modules page."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if store.oneTapImportEnabled, canImport,
                   case .installedApproved = state {
                    Button(L10n.t("重新导入", "Re-import")) {
                        tapImport()
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                }
                if store.hasRawUpdate(plugin) {
                    let ignored = store.isUpdateIgnored(plugin)
                    Button {
                        if ignored {
                            store.unignoreUpdate(plugin)
                        } else {
                            store.ignoreUpdate(plugin)
                        }
                    } label: {
                        Label(ignored
                              ? L10n.t("已忽略此版本，点此取消忽略", "Version ignored — tap to unignore")
                              : L10n.t("忽略此版本", "Ignore This Version"),
                              systemImage: ignored ? "bell" : "bell.slash")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var busyRow: some View {
        HStack(spacing: 10) {
            Group {
                switch importer.phase {
                case .downloading(let fraction):
                    // Same ring + label as the app detail page.
                    HStack(spacing: 8) {
                        DownloadProgressRing(fraction: fraction,
                                             color: .white, size: 26)
                        Text(L10n.t("下载中 · 点按取消",
                                    "Downloading · Tap to Cancel"))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                    }
                case .working(let text):
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(text)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                    }
                default:
                    EmptyView()
                }
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity, minHeight: 26)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background(Color(red: 0.145, green: 0.569, blue: 1),
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture {
                if case .downloading = importer.phase {
                    importer.cancel()
                }
            }
            // Downloading: tapping the row cancels, like the
            // app detail primary button. Working phases are
            // not cancellable and show text status only.
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        if !store.oneTapImportEnabled || !canImport {
            if let url = plugin.releasePageURL {
                mainButton(title: L10n.t("前往 Release 下载",
                                         "Download from Release"),
                           icon: "square.and.arrow.down",
                           enabled: true) { openURL(url) }
            }
        } else {
            switch state {
            case .installedApproved:
                mainButton(
                    title: L10n.t("已安装 v\(plugin.approvedVersion)",
                                  "Installed v\(plugin.approvedVersion)"),
                    icon: "checkmark.circle.fill",
                    enabled: false) {}
            case .installedMarked, .installedUnknownVersion:
                mainButton(title: importButtonTitle,
                           icon: "arrow.down.app",
                           enabled: true) { tapImport() }
            case .notInstalled:
                mainButton(
                    title: L10n.t("导入 v\(plugin.approvedVersion)",
                                  "Import v\(plugin.approvedVersion)"),
                    icon: "arrow.down.app",
                    enabled: true) { tapImport() }
            }
        }
    }

    private func mainButton(title: String, icon: String, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(enabled ? Color.white : Color.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 26)
                .padding(.vertical, 10)
                .background(enabled
                                ? Color(red: 0.145, green: 0.569, blue: 1)
                                : Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var importButtonTitle: String {
        if store.hasRawUpdate(plugin) {
            return L10n.t("更新到 v\(plugin.approvedVersionText)",
                          "Update to v\(plugin.approvedVersionText)")
        }
        return L10n.t("导入 v\(plugin.approvedVersion)",
                      "Import v\(plugin.approvedVersion)")
    }

    private func tapImport() {
        let conflicts = store.installedConflicts(of: plugin)
        guard conflicts.isEmpty else {
            alertMessage = L10n.t(
                "与已安装的 \(conflicts.joined(separator: "、")) 冲突，不能同装。请先卸载对方再导入。",
                "Conflicts with installed \(conflicts.joined(separator: ", ")); do not install together. Uninstall the other plugin first.")
            return
        }
        // Enabling one-tap import already required agreeing
        // to the risk warning; no second prompt here.
        beginImport()
    }

    private func beginImport() {
        if state != .notInstalled,
           store.installRecord(for: plugin.id) == nil {
            showingOverwrite = true
        } else {
            proceedImport()
        }
    }

    private func proceedImport() {
        importer.start(plugin: plugin, store: store)
    }

    /// Best-effort upstream release notes for the approved
    /// version. Any failure just hides the section.
    private func loadReleaseNotes() async {
        // Cached notes show immediately; the fetch below only
        // refreshes them in the background.
        if releaseNotes == nil {
            releaseNotes = store.cachedReleaseNotes(for: plugin)
        }
        defer { notesResolved = true }
        guard let tag = plugin.releaseTag,
              let encoded = tag.addingPercentEncoding(
                  withAllowedCharacters: .urlPathAllowed),
              let url = URL(string:
                  "https://api.github.com/repos/\(plugin.repo)/releases/tags/\(encoded)")
        else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json",
                         forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared
                  .data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data)
                  as? [String: Any],
              let body = object["body"] as? String else { return }
        let trimmed = body.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let text = String(trimmed.prefix(8000))
            releaseNotes = text
            store.cacheReleaseNotes(text, for: plugin)
        }
    }

    private func warningRow(icon: String, color: Color,
                            text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline)
            .foregroundStyle(color)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 14))
    }

}
