import SwiftUI
import UIKit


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
        // First launch defaults enabled; a stored user choice
        // (including from a backup) always wins.
        AppDefaults.store.register(
            defaults: [Self.pluginSourceKey: true])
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
    nonisolated static func isSafeDataPath(_ path: String) -> Bool {
        let blocked: Set<String> = [
            "Tweaks", "Applications", "Data", "SideStore",
            "SideStoreTranslator", "LCOrbit", "PluginBackups", "PluginDisabled",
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
        // Bidirectional: either side declaring the conflict counts.
        plugins.filter { other in
            other.id != plugin.id
                && (plugin.conflicts.contains(other.id)
                    || other.conflicts.contains(plugin.id))
        }.compactMap { other in
            guard let state = installStates[other.id],
                  state != .notInstalled,
                  !isDisabled(state)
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
        if let url = PluginPaths.disabledURL(for: plugin) {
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

    func isDisabled(_ state: PluginInstallState) -> Bool {
        if case .disabled = state { return true }
        return false
    }

    /// Move the plugin out of UIAddOns (disable) or back in
    /// (enable). Mirrors are deleted on disable so guest-side
    /// copies stop loading too. Takes effect after a full
    /// LiveContainer restart; the running copy cannot unload.
    @discardableResult
    func setEnabled(_ enabled: Bool,
                    for plugin: CatalogPlugin) -> Bool {
        // Enabling must not load alongside a conflicting plugin
        // that was imported while this one was disabled.
        if enabled, !installedConflicts(of: plugin).isEmpty {
            return false
        }
        guard let active = PluginPaths.installURL(for: plugin),
              let parked = PluginPaths.disabledURL(for: plugin),
              let dir = enabled ? PluginPaths.addOns
                                : PluginPaths.disabledDir
        else { return false }
        let from = enabled ? parked : active
        let to = enabled ? active : parked
        guard FileManager.default.fileExists(atPath: from.path),
              !FileManager.default.fileExists(atPath: to.path)
        else { return false }
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: from, to: to)
        } catch { return false }
        if !enabled {
            for mirror in PluginPaths.mirrorURLs(for: plugin) {
                try? FileManager.default.removeItem(at: mirror)
            }
        }
        refreshInstallStates()
        return true
    }

    func hasBackup(_ plugin: CatalogPlugin) -> Bool {
        PluginPaths.existingBackupURL(for: plugin) != nil
    }

    /// Restore the previous version from PluginBackups. The
    /// current file (active or parked) is swapped into the
    /// backup slot first, so restoring again undoes it; any
    /// failure rolls every move back. The install record is
    /// dropped: it described the replaced version.
    @discardableResult
    func restoreBackup(_ plugin: CatalogPlugin) -> Bool {
        guard let backup = PluginPaths.existingBackupURL(for: plugin),
              let destination = PluginPaths.installURL(for: plugin)
        else { return false }
        let parked = PluginPaths.disabledURL(for: plugin)
        let current = [destination, parked]
            .compactMap { $0 }
            .first {
                FileManager.default.fileExists(atPath: $0.path)
            }
        // Restoring with nothing installed loads the backup, so
        // it needs the same conflict check as enabling.
        if current == nil,
           !installedConflicts(of: plugin).isEmpty {
            return false
        }
        // A disabled plugin's backup goes back to the parked
        // slot; restoring must not silently re-enable it.
        let target = (current != nil && current == parked)
            ? parked! : destination
        var moved: [(from: URL, to: URL)] = []
        do {
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            if let current {
                let swap = backup.deletingLastPathComponent()
                    .appendingPathComponent(
                        ".swap-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: current,
                                                 to: swap)
                moved.append((current, swap))
                try FileManager.default.moveItem(at: backup,
                                                 to: target)
                moved.append((backup, target))
                try FileManager.default.moveItem(at: swap,
                                                 to: backup)
                moved.append((swap, backup))
            } else {
                try FileManager.default.moveItem(at: backup,
                                                 to: target)
                moved.append((backup, target))
            }
        } catch {
            PluginFileRollback.restore(moved)
            return false
        }
        for mirror in PluginPaths.mirrorURLs(for: plugin) {
            try? FileManager.default.removeItem(at: mirror)
        }
        if installRecords.removeValue(forKey: plugin.id) != nil {
            persistRecords()
        }
        refreshInstallStates()
        return true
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
    nonisolated static func parse(_ data: Data) -> [CatalogPlugin]? {
        guard let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let schema = root["schemaVersion"] as? Int, schema == 1,
              let rawPlugins = root["plugins"] as? [[String: Any]] else {
            return nil
        }
        return rawPlugins.compactMap { raw in
            guard let id = raw["id"] as? String, !id.isEmpty,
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
            let nameDict = raw["name"] as? [String: Any]
            let nameZh = (nameDict?["zh"] as? String) ?? (raw["name"] as? String)
            let nameEn = (nameDict?["en"] as? String) ?? (raw["name"] as? String)
            guard !(nameZh ?? "").isEmpty || !(nameEn ?? "").isEmpty else {
                return nil
            }
            let description = raw["description"] as? [String: Any]
            let uuids = (approved["uuids"] as? [String: Any])?
                .values.compactMap { $0 as? String } ?? []
            return CatalogPlugin(
                id: id,
                nameZh: nameZh,
                nameEn: nameEn,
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
                // Parked copy: installed but disabled, never
                // reported as not installed.
                if let parked = PluginPaths.disabledURL(for: plugin),
                   FileManager.default.fileExists(atPath: parked.path) {
                    let approved = Set(plugin.approvedUUIDs)
                    if !cachedUUIDs(parked).isDisjoint(with: approved) {
                        states[plugin.id] =
                            .disabled(label: plugin.approvedVersion)
                    } else if let marker = cachedMarker(parked) {
                        states[plugin.id] =
                            .disabled(label: marker.version)
                    } else {
                        states[plugin.id] = .disabled(label: "")
                    }
                } else {
                    states[plugin.id] = .notInstalled
                }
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
        case .installedApproved, .disabled:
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
