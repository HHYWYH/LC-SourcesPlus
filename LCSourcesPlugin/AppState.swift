import Foundation
import UIKit

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var entries: [AppEntry] = []
    /// Maintained alongside `entries` so the filter bar does not
    /// re-filter the whole list on every render.
    @Published private(set) var updateCount = 0
    @Published private(set) var installedApps: [InstalledApp] = []
    @Published private(set) var sourceNames: [String] = []
    /// Source display names keyed by normalized URL. Names must
    /// never be matched to URLs by array index: disabled or
    /// failed sources shift indices and names land on wrong URLs.
    @Published private(set) var sourceNameByURL: [String: String] =
        AppDefaults.store.dictionary(forKey: "SourceNameByURL")
            as? [String: String] ?? [:]
    @Published private(set) var sourceURLs: [URL] = []
    @Published private(set) var disabledSourceURLs: Set<String> = LiveContainerDiscovery.disabledSourceURLs
    @Published private(set) var scannedInstalledCount = 0
    @Published private(set) var installedFromOfficialAPI = false
    @Published private(set) var appGroupPath: String?
    @Published private(set) var scanLocations: [LiveContainerDiscovery.ScanLocation] = []
    @Published private(set) var errors: [String] = []
    @Published private(set) var isLoading = false
    /// True while sources refresh from the network behind already
    /// published (cached) entries; drives the subtle updating indicator.
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastLoadedAt: Date?
    /// Aggregate-source update hints: installed apps the
    /// enabled sources do not cover, found in the built-in
    /// aggregate sources. Hint only: not counted in
    /// `updateCount`/badge, never silently installed (silent
    /// install arms only for `entries`, and these never enter
    /// it); manual install from the detail page stays available.
    @Published private(set) var aggregateEntries: [AppEntry] = []

    /// Live-filtered aggregate hints. Entries are re-stamped
    /// after every installed scan / preference change / aggregate
    /// refresh (see `reconcileAggregateHints`), so their
    /// installed/update state is current and `updateInfo`
    /// already accounts for ignored versions.
    var visibleAggregateHints: [AppEntry] {
        aggregateEntries.filter { $0.isInstalled && $0.updateInfo != nil }
    }

    private var lastVisibleAggregateIDs: Set<String> = []

    /// Re-stamp aggregate entries with the current installed
    /// list and ignored flags, so the detail page (which reads
    /// `aggregateEntries`) reflects an install/ignore made from
    /// it instead of falling back to the stale opening snapshot.
    /// Matching reuses `InstalledAppMatching` (aliases + learned
    /// Bundle IDs), same as the main list.
    private func restampAggregate() {
        guard !aggregateEntries.isEmpty else { return }
        let index = InstalledAppMatching.index(installedApps)
        let stamped = aggregateEntries.map { entry -> AppEntry in
            var entry = entry
            entry.installed = InstalledAppMatching.match(
                sourceBundleIdentifier: entry.app.bundleIdentifier,
                in: index) // didSet recomputes raw update info
            if let latest = entry.latestVersion {
                entry.updateIgnored = IgnoredVersions.isIgnored(
                    ignoredVersions,
                    bundleIdentifier: entry.app.bundleIdentifier,
                    version: latest.version,
                    buildVersion: latest.buildVersion)
            } else {
                entry.updateIgnored = false
            }
            return entry
        }
        if stamped != aggregateEntries { aggregateEntries = stamped }
    }

    /// After an installed scan (never from a view computed
    /// property): hints that just disappeared were installed or
    /// ignored, so clear their downloaded-file ready state --
    /// the entries-based cleanup never sees aggregate entries.
    func reconcileAggregateHints() {
        restampAggregate()
        let now = Set(visibleAggregateHints.map {
            BundleID.normalized($0.app.bundleIdentifier)
        })
        for id in lastVisibleAggregateIDs.subtracting(now) {
            DownloadManager.shared.clearReady(id)
        }
        lastVisibleAggregateIDs = now
    }
    static let aggregateDetectionKey = "AggregateUpdateDetectionEnabled"
    var aggregateDetectionEnabled: Bool {
        AppDefaults.store.bool(forKey: Self.aggregateDetectionKey)
    }

    /// Install/update most recently launched from this app, if any.
    /// While set, the installed list is re-scanned periodically so the
    /// update list refreshes itself once LiveContainer finishes.
    private(set) var pendingInstall: PendingInstall?
    private var pendingPollTask: Task<Void, Never>?
    /// Download URLs whose source switch the user confirmed on
    /// the card button (second tap); consumed by SilentInstall.
    var approvedSwitches: Set<URL> = []

    // MARK: User preferences (persisted)

    private static let sortOrderKey = "EntrySortOrder"
    private static let favoritesKey = "FavoriteBundleIDs"
    private static let ignoredVersionsKey = "IgnoredUpdateVersions"
    private static let hiddenAppsKey = "HiddenBundleIDs"
    private static let hiddenNamesKey = "HiddenAppNames"
    private static let installOriginsKey = "InstallOriginsV1"

    @Published private(set) var sortOrder: EntrySortOrder
    @Published private(set) var favoriteBundleIDs: Set<String>
    @Published private(set) var ignoredVersions: Set<String>
    /// Apps the user hid from source lists, by normalized
    /// Bundle ID. Filtered while building entries, except
    /// installed ones stay visible.
    @Published private(set) var hiddenBundleIDs: Set<String>
    @Published private(set) var hiddenAppNames: [String: String]
    /// Install origin per normalized bundle ID (see InstallOrigin).
    private(set) var installOrigins: [String: InstallOrigin] = [:]

    private init() {
        sortOrder = EntrySortOrder(
            rawValue: AppDefaults.store.string(forKey: Self.sortOrderKey) ?? "")
            ?? .recentlyUpdated
        favoriteBundleIDs = Set(
            AppDefaults.store.stringArray(forKey: Self.favoritesKey) ?? [])
        ignoredVersions = Set(
            AppDefaults.store.stringArray(forKey: Self.ignoredVersionsKey) ?? [])
        hiddenBundleIDs = Set(
            AppDefaults.store.stringArray(forKey: Self.hiddenAppsKey) ?? [])
        hiddenAppNames = AppDefaults.store
            .dictionary(forKey: Self.hiddenNamesKey) as? [String: String] ?? [:]
        if let data = AppDefaults.store.data(
            forKey: Self.installOriginsKey) {
            installOrigins = (try? JSONDecoder().decode(
                [String: InstallOrigin].self, from: data)) ?? [:]
        }
    }

    private func persistOrigins() {
        if let data = try? JSONEncoder().encode(installOrigins) {
            AppDefaults.store.set(data, forKey: Self.installOriginsKey)
        }
    }

    func originMatch(for entry: AppEntry) -> OriginMatch {
        OriginMatch.match(
            installOrigins[BundleID.normalized(entry.app.bundleIdentifier)],
            source: SourceURLNormalizer.normalized(entry.sourceURL),
            repo: entry.githubRepo,
            version: entry.installed?.version,
            build: entry.installed?.buildVersion)
    }

    var originBackupRows: [[String]] {
        installOrigins.sorted { $0.key < $1.key }.map {
            [$0.key, $0.value.source, $0.value.repo ?? "",
             $0.value.installedVersion, $0.value.installedBuild ?? ""]
        }
    }

    func importOrigins(_ rows: [[String]]) {
        for row in rows where row.count >= 4 {
            installOrigins[BundleID.normalized(row[0])] = InstallOrigin(
                source: SourceURLNormalizer.normalized(row[1]),
                repo: row[2].isEmpty ? nil : row[2],
                installedVersion: row[3],
                installedBuild: row.count > 4 && !row[4].isEmpty
                    ? row[4] : nil)
        }
        persistOrigins()
        applyEntryPreferences()
    }

    func setSortOrder(_ order: EntrySortOrder) {
        sortOrder = order
        AppDefaults.store.set(order.rawValue, forKey: Self.sortOrderKey)
    }

    func toggleFavorite(_ entry: AppEntry) {
        favoriteBundleIDs = FavoriteApps.toggled(
            favoriteBundleIDs, bundleIdentifier: entry.app.bundleIdentifier)
        AppDefaults.store.set(Array(favoriteBundleIDs).sorted(),
                                  forKey: Self.favoritesKey)
        applyEntryPreferences()
    }

    func hideApp(_ entry: AppEntry) {
        let id = BundleID.normalized(entry.app.bundleIdentifier)
        hiddenBundleIDs.insert(id)
        hiddenAppNames[id] = entry.app.name
        persistHidden()
        assignEntries(entries.filter {
            BundleID.normalized($0.app.bundleIdentifier) != id
                || $0.isInstalled
        })
    }

    func unhideAllApps() {
        hiddenBundleIDs.removeAll()
        hiddenAppNames.removeAll()
        persistHidden()
        Task { await load() }
    }

    func unhideApp(_ id: String) {
        hiddenBundleIDs.remove(id)
        hiddenAppNames[id] = nil
        persistHidden()
        Task { await load() }
    }

    /// Restore hidden list from a backup (merge).
    func importHidden(_ rows: [[String]]) {
        for row in rows where row.count >= 1 {
            let id = BundleID.normalized(row[0])
            hiddenBundleIDs.insert(id)
            if row.count >= 2, !row[1].isEmpty { hiddenAppNames[id] = row[1] }
        }
        persistHidden()
        // Filter immediately instead of waiting for the next load.
        Task { await load() }
    }

    var hiddenBackupRows: [[String]] {
        hiddenBundleIDs.sorted().map { [$0, hiddenAppNames[$0] ?? ""] }
    }

    private func persistHidden() {
        AppDefaults.store.set(Array(hiddenBundleIDs).sorted(),
                              forKey: Self.hiddenAppsKey)
        AppDefaults.store.set(hiddenAppNames, forKey: Self.hiddenNamesKey)
    }

    /// Ignore the update version currently offered for this entry.
    func ignoreUpdate(_ entry: AppEntry) {
        // Ignore every enabled source's current version for this
        // app, not just the tapped card's: a slightly lower version
        // from another source must not keep the badge alive. A
        // future higher release prompts again.
        let id = BundleID.normalized(entry.app.bundleIdentifier)
        var targets = entries.filter {
            BundleID.normalized($0.app.bundleIdentifier) == id
                && $0.rawUpdateInfo != nil
        }
        if targets.isEmpty { targets = [entry] }
        for target in targets {
            guard let latest = target.latestVersion else { continue }
            ignoredVersions.insert(IgnoredVersions.key(
                bundleIdentifier: target.app.bundleIdentifier,
                version: latest.version, buildVersion: latest.buildVersion))
        }
        AppDefaults.store.set(Array(ignoredVersions).sorted(),
                                  forKey: Self.ignoredVersionsKey)
        applyEntryPreferences()
    }

    /// Ignore the currently offered update version of every app
    /// with an update available. Only these versions are ignored;
    /// a newer release of any of them prompts again.
    func ignoreAllUpdates() {
        for entry in entries where entry.updateInfo != nil {
            guard let latest = entry.latestVersion else { continue }
            ignoredVersions.insert(IgnoredVersions.key(
                bundleIdentifier: entry.app.bundleIdentifier,
                version: latest.version, buildVersion: latest.buildVersion))
        }
        AppDefaults.store.set(Array(ignoredVersions).sorted(),
                                  forKey: Self.ignoredVersionsKey)
        applyEntryPreferences()
    }

    /// Drop every ignored-version record; updates that are still
    /// the latest offered version prompt again.
    func clearAllIgnoredUpdates() {
        guard !ignoredVersions.isEmpty else { return }
        ignoredVersions = []
        AppDefaults.store.set([String](),
                                  forKey: Self.ignoredVersionsKey)
        applyEntryPreferences()
    }

    func unignoreUpdate(_ entry: AppEntry) {
        // Same scope as ignoreUpdate: every source's current version.
        let id = BundleID.normalized(entry.app.bundleIdentifier)
        var targets = entries.filter {
            BundleID.normalized($0.app.bundleIdentifier) == id
        }
        if targets.isEmpty { targets = [entry] }
        for target in targets {
            guard let latest = target.latestVersion else { continue }
            ignoredVersions.remove(IgnoredVersions.key(
                bundleIdentifier: target.app.bundleIdentifier,
                version: latest.version, buildVersion: latest.buildVersion))
        }
        AppDefaults.store.set(Array(ignoredVersions).sorted(),
                                  forKey: Self.ignoredVersionsKey)
        applyEntryPreferences()
    }

    /// Stamp favorite/ignored flags onto entries from persisted prefs.
    /// Assigns only when a flag actually changes, so toggling one
    /// favorite does not invalidate the whole list.
    private func applyEntryPreferences() {
        let stamped = entries.map { entry -> AppEntry in
            var entry = entry
            entry.isFavorite = FavoriteApps.contains(
                favoriteBundleIDs, bundleIdentifier: entry.app.bundleIdentifier)
            if let latest = entry.latestVersion {
                entry.updateIgnored = IgnoredVersions.isIgnored(
                    ignoredVersions, bundleIdentifier: entry.app.bundleIdentifier,
                    version: latest.version, buildVersion: latest.buildVersion)
            } else {
                entry.updateIgnored = false
            }
            entry.originMatch = originMatch(for: entry)
            return entry
        }
        assignEntries(stamped) // no-ops when identical
        reconcileAggregateHints()
    }

    var updates: [AppEntry] { entries.filter { $0.updateInfo != nil } }

    /// Single entry-assignment point: skips identical lists entirely
    /// (republishing equal entries re-rendered every card and froze
    /// scrolling) and keeps `updateCount` in sync.
    private func assignEntries(_ newEntries: [AppEntry]) {
        // An update that just landed makes its ready file stale.
        // Reinstalls and downgrades keep theirs.
        let wasOutdated = Set(entries.filter { $0.updateInfo != nil }
            .map(\.app.bundleIdentifier))
        let stillOutdated = Set(newEntries.filter { $0.updateInfo != nil }
            .map(\.app.bundleIdentifier))
        for entry in newEntries where entry.isInstalled
            && wasOutdated.contains(entry.app.bundleIdentifier)
            && !stillOutdated.contains(entry.app.bundleIdentifier) {
            DownloadManager.shared.clearReady(entry.app.bundleIdentifier)
        }
        guard newEntries != entries else { return }
        entries = newEntries
        // Same app in multiple sources counts once.
        // Non-matching-source updates prompt on their card only.
        updateCount = Set(newEntries.compactMap {
            $0.countsAsUpdate ? $0.app.bundleIdentifier.lowercased() : nil
        }).count
    }

    struct BuiltList: Sendable {
        var entries: [AppEntry]
        var sourceNames: [String]
        var sourceNameByURL: [String: String]
        var errors: [String]
    }

    /// Build entries from per-source slots. Pure and nonisolated so it
    /// runs off the main actor; preferences are stamped during the
    /// build instead of a second full-list map afterwards.
    nonisolated static func buildEntries(
        slots: [SourceService.FetchedSource?], slotErrors: [String?],
        installedApps: [InstalledApp],
        favorites: Set<String>, ignored: Set<String>,
        hidden: Set<String> = [],
        origins: [String: InstallOrigin] = [:]) -> BuiltList {
        let installedByID = InstalledAppMatching.index(installedApps)
        var newEntries: [AppEntry] = []
        var names: [String] = []
        var nameByURL: [String: String] = [:]
        for fetched in slots.compactMap({ $0 }) {
            if !names.contains(fetched.name) { names.append(fetched.name) }
            nameByURL[SourceURLNormalizer.normalized(fetched.url)] = fetched.name
            for (occurrence, app) in fetched.apps.enumerated()
            where !app.bundleIdentifier.isEmpty {
                let matched = InstalledAppMatching.match(
                    sourceBundleIdentifier: app.bundleIdentifier,
                    in: installedByID)
                // Hidden apps are filtered at parse time;
                // installed ones stay visible.
                if matched == nil,
                   hidden.contains(BundleID.normalized(app.bundleIdentifier)) {
                    continue
                }
                var entry = AppEntry(
                    app: app, sourceName: fetched.name, sourceURL: fetched.url,
                    installed: matched,
                    occurrence: occurrence)
                entry.isFavorite = FavoriteApps.contains(
                    favorites, bundleIdentifier: app.bundleIdentifier)
                if let latest = entry.latestVersion {
                    entry.updateIgnored = IgnoredVersions.isIgnored(
                        ignored, bundleIdentifier: app.bundleIdentifier,
                        version: latest.version,
                        buildVersion: latest.buildVersion)
                }
                entry.originMatch = OriginMatch.match(
                    origins[BundleID.normalized(app.bundleIdentifier)],
                    source: SourceURLNormalizer.normalized(fetched.url),
                    repo: entry.githubRepo,
                    version: matched?.version,
                    build: matched?.buildVersion)
                newEntries.append(entry)
            }
        }
        // One card per bundle ID + source: a source listing the
        // same app twice keeps its highest version only. The same
        // app in different sources stays separate cards.
        var deduped: [AppEntry] = []
        var indexByKey: [String: Int] = [:]
        for entry in newEntries {
            let key = BundleID.normalized(entry.app.bundleIdentifier)
                + "|" + SourceURLNormalizer.normalized(entry.sourceURL)
            if let index = indexByKey[key] {
                let existing = deduped[index]
                let order = VersionComparator.compare(
                    VersionComparator.comparable(
                        entry.latestVersion?.version ?? ""),
                    VersionComparator.comparable(
                        existing.latestVersion?.version ?? ""))
                if order == .orderedDescending
                    || (order == .orderedSame
                        && VersionComparator.compareBuild(
                            entry.latestVersion?.buildVersion,
                            existing.latestVersion?.buildVersion)
                            == .orderedDescending) {
                    deduped[index] = entry
                }
            } else {
                indexByKey[key] = deduped.count
                deduped.append(entry)
            }
        }
        newEntries = deduped
        // Same app in multiple sources: cards show their source
        // name in the meta line so the copies are distinguishable.
        let counts = Dictionary(newEntries.map {
            (BundleID.normalized($0.app.bundleIdentifier), 1)
        }, uniquingKeysWith: +)
        for i in newEntries.indices {
            let id = BundleID.normalized(
                newEntries[i].app.bundleIdentifier)
            newEntries[i].showsSourceName = (counts[id] ?? 0) > 1
        }
        // Learn aliases for unmatched entries whose name and latest
        // version exactly match an installed app (wrong source ID).
        for i in newEntries.indices where newEntries[i].installed == nil {
            guard let latest = newEntries[i].latestVersion?.version,
                  let found = installedApps.first(where: {
                      $0.name.caseInsensitiveCompare(
                          newEntries[i].app.name) == .orderedSame
                          && $0.version == latest
                  }) else { continue }
            BundleIDAliases.learn(
                source: newEntries[i].app.bundleIdentifier,
                actual: found.bundleIdentifier)
            newEntries[i].installed = found
        }
        return BuiltList(entries: newEntries, sourceNames: names,
                         sourceNameByURL: nameByURL,
                         errors: slotErrors.compactMap { $0 })
    }

    private func publishBuilt(_ built: BuiltList) {
        assignEntries(built.entries)
        if built.sourceNames != sourceNames { sourceNames = built.sourceNames }
        var merged = sourceNameByURL
        for (key, name) in built.sourceNameByURL where !name.isEmpty {
            merged[key] = name
        }
        if merged != sourceNameByURL {
            sourceNameByURL = merged
            AppDefaults.store.set(merged, forKey: "SourceNameByURL")
        }
        if built.errors != errors { errors = built.errors }
    }

    /// Build off-main, publish on main.
    private func publish(slots: [SourceService.FetchedSource?],
                         slotErrors: [String?]) async {
        let installed = installedApps
        let favorites = favoriteBundleIDs
        let ignored = ignoredVersions
        let hidden = hiddenBundleIDs
        let origins = installOrigins
        let built = await Task.detached(priority: .userInitiated) {
            Self.buildEntries(slots: slots, slotErrors: slotErrors,
                              installedApps: installed,
                              favorites: favorites, ignored: ignored,
                              hidden: hidden, origins: origins)
        }.value
        publishBuilt(built)
    }

    nonisolated private static let lastSourceURLsKey = "LastSourceURLs"

    private struct InstantSnapshot: Sendable {
        var urls: [URL]
        var slots: [SourceService.FetchedSource?]
        var built: BuiltList
    }

    // MARK: Loading

    /// Load sources cache-first, then refresh from the network.
    ///
    /// v1.12 still froze: every source completion rebuilt and
    /// republished all entries on the main actor, even for 304 /
    /// identical bodies, and the cache pass waited for the installed
    /// scan. Now: cached entries publish before discovery (from the
    /// persisted source list), entry building
    /// runs off-main, and when a cache exists the network pass
    /// publishes once at the end only if some source actually changed.
    /// `forceNetwork` (pull-to-refresh / manual refresh) skips
    /// conditional revalidation and shows the updating indicator;
    /// automatic loads are silent (no indicator), matching the
    /// plugin catalog's silent refresh.
    func load(forceNetwork: Bool = false) async {
        if SafeMode.isActive {
            DiagnosticsLog.record("load skipped: safe mode")
            return
        }
        if isLoading {
            // Remember the request; the running load repeats once.
            reloadRequested = true
            forceRequested = forceRequested || forceNetwork
            return
        }
        isLoading = true
        defer { isLoading = false }
        var force = forceNetwork
        repeat {
            reloadRequested = false
            forceRequested = false
            await performLoad(forceNetwork: force, silent: !force)
            force = forceRequested
        } while reloadRequested
    }

    private var reloadRequested = false
    private var forceRequested = false

    private func performLoad(forceNetwork: Bool, silent: Bool) async {
        defer { isRefreshing = false }

        // Instant cache pass, before discovery: reopening shows the
        // previous list immediately instead of 正在读取源.
        var instant: InstantSnapshot?
        if entries.isEmpty {
            let favorites = favoriteBundleIDs
            let ignored = ignoredVersions
            let hidden = hiddenBundleIDs
            let origins = installOrigins
            instant = await Task.detached(priority: .userInitiated) {
                () -> InstantSnapshot? in
                let rawURLs = AppDefaults.store
                    .stringArray(forKey: Self.lastSourceURLsKey) ?? []
                var urls = rawURLs.compactMap(
                    LiveContainerDiscovery.parseSourceURLString)
                guard !urls.isEmpty else { return nil }
                let slots = urls.map { SourceService.cachedSource(for: $0) }
                guard slots.contains(where: { $0 != nil }) else { return nil }
                let installed: [InstalledApp] = []
                let built = Self.buildEntries(
                    slots: slots,
                    slotErrors: Array(repeating: nil, count: urls.count),
                    installedApps: installed,
                    favorites: favorites, ignored: ignored, hidden: hidden,
                    origins: origins)
                return InstantSnapshot(urls: urls, slots: slots, built: built)
            }.value
            if let instant {
                sourceURLs = instant.urls
                publishBuilt(instant.built)
            }
        }

        var discovery = await Task.detached(priority: .userInitiated) {
            LiveContainerDiscovery.discover()
        }.value
        // Prefer the host's own app list when the add-on channel
        // exists; file scanning stays as fallback.
        if let official = LiveContainerDiscovery.officialInstalledApps(),
           !official.isEmpty {
            discovery.installedApps = official
            discovery.scannedInstalledCount = official.count
            discovery.installedFromOfficialAPI = true
        }
        applyDiscovery(discovery)

        // Self-managed source list. First launch seeds it once from
        // LiveContainer's native list, then the two are independent.
        if !AppDefaults.store.bool(forKey: LiveContainerDiscovery.managedSourcesSeededKey) {
            LiveContainerDiscovery.managedSourceURLs = discovery.sourceURLs
            AppDefaults.store.set(true, forKey: LiveContainerDiscovery.managedSourcesSeededKey)
        }
        // Default sources, added once (deduped by URL for
        // existing users). The flag means a deleted default
        // stays deleted; Manage Sources can restore them.
        if !AppDefaults.store.bool(
            forKey: LiveContainerDiscovery.defaultSourcesSeededKey) {
            var managed = LiveContainerDiscovery.managedSourceURLs
            var disabled = LiveContainerDiscovery.disabledSourceURLs
            for url in LiveContainerDiscovery.defaultSourceURLs
            where !SourceURLNormalizer.contains(managed, url) {
                managed.append(url)
                disabled.insert(url.absoluteString)
            }
            LiveContainerDiscovery.managedSourceURLs = managed
            LiveContainerDiscovery.disabledSourceURLs = disabled
            AppDefaults.store.set(
                true,
                forKey: LiveContainerDiscovery.defaultSourcesSeededKey)
        }
        // Clean up duplicate managed entries (same normalized URL)
        // left by earlier restore/seed overlap.
        let dedupedManaged = Self.deduped(
            LiveContainerDiscovery.managedSourceURLs)
        if dedupedManaged.count
            != LiveContainerDiscovery.managedSourceURLs.count {
            LiveContainerDiscovery.managedSourceURLs = dedupedManaged
        }
        disabledSourceURLs = LiveContainerDiscovery.disabledSourceURLs
        let urls = dedupedManaged
            .filter { !disabledSourceURLs.contains($0.absoluteString) }
        sourceURLs = urls
        AppDefaults.store.set(urls.map(\.absoluteString),
                              forKey: Self.lastSourceURLsKey)

        guard !urls.isEmpty else {
            assignEntries([])
            sourceNames = []
            errors = []
            lastLoadedAt = Date()
            recordHistory()
            await refreshAggregate(enabledURLs: urls,
                                   forceNetwork: forceNetwork)
            SafeMode.succeeded()
            return
        }

        // Per-source slots keep the published list in source order.
        var slots: [SourceService.FetchedSource?] =
            Array(repeating: nil, count: urls.count)
        var slotErrors: [String?] = Array(repeating: nil, count: urls.count)

        // Cache pass (reusing the instant decode when the source list
        // is unchanged), re-matched against the fresh installed scan.
        let cachedSlots: [SourceService.FetchedSource?]
        if let instant, instant.urls == urls {
            cachedSlots = instant.slots
        } else {
            cachedSlots = await Task.detached(priority: .userInitiated) {
                urls.map { SourceService.cachedSource(for: $0) }
            }.value
        }
        for (index, fetched) in cachedSlots.enumerated() {
            slots[index] = fetched
        }
        let hasCache = slots.contains(where: { $0 != nil })
        if hasCache {
            await publish(slots: slots, slotErrors: slotErrors)
        }

        // Network pass. With a cache on screen, collect everything and
        // publish once at the end, only if a body actually changed
        // (hash compare; 304 and identical 200s are unchanged) or an
        // error state changed. Without a cache, publish progressively
        // so the first source to land shows immediately.
        if !silent { isRefreshing = true }
        var contentChanged = false
        typealias Outcome = (index: Int, result: Result<SourceService.FetchedSource, Error>)
        await withTaskGroup(of: Outcome.self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await SourceService.fetch(
                            url, forceNetwork: forceNetwork)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for await outcome in group {
                switch outcome.result {
                case .success(let fetched):
                    if !SourceCacheLogic.isUnchanged(
                        cachedHash: cachedSlots[outcome.index]?.contentHash,
                        newHash: fetched.contentHash) {
                        contentChanged = true
                    }
                    slots[outcome.index] = fetched
                    if slotErrors[outcome.index] != nil {
                        slotErrors[outcome.index] = nil
                        contentChanged = true
                    }
                case .failure(let error):
                    // Failure keeps any cached copy, no error shown.
                    if slots[outcome.index] == nil {
                        let message = "\(urls[outcome.index].absoluteString)：\(error.localizedDescription)"
                        if slotErrors[outcome.index] != message {
                            slotErrors[outcome.index] = message
                            contentChanged = true
                        }
                    }
                }
                if !hasCache {
                    await publish(slots: slots, slotErrors: slotErrors)
                }
            }
        }
        if hasCache && contentChanged {
            await publish(slots: slots, slotErrors: slotErrors)
        }
        isRefreshing = false
        lastLoadedAt = Date()
        recordHistory()
        DiagnosticsLog.record(
            "load finished entries=\(entries.count) updates=\(updateCount) errors=\(errors.count)")
        await refreshAggregate(enabledURLs: urls,
                               forceNetwork: forceNetwork)
        SafeMode.succeeded()
    }

    /// Aggregate detection (default off): fetch built-in
    /// sources the user has not enabled, keep only installed
    /// apps no enabled source covers and that have an update.
    /// Same Bundle ID in an aggregate source may be someone
    /// else's modified build, hence hint-only + manual install.
    private func refreshAggregate(enabledURLs: [URL],
                                  forceNetwork: Bool) async {
        guard aggregateDetectionEnabled else {
            if !aggregateEntries.isEmpty { aggregateEntries = [] }
            return
        }
        let enabledKeys = Set(enabledURLs.map(
            SourceURLNormalizer.normalized))
        let aggregateURLs = LiveContainerDiscovery.defaultSourceURLs
            .filter { !enabledKeys.contains(
                SourceURLNormalizer.normalized($0)) }
        guard !aggregateURLs.isEmpty else { return }
        var slots: [SourceService.FetchedSource?] =
            Array(repeating: nil, count: aggregateURLs.count)
        await withTaskGroup(
            of: (Int, SourceService.FetchedSource?).self) { group in
            for (index, url) in aggregateURLs.enumerated() {
                group.addTask {
                    (index, try? await SourceService.fetch(
                        url, forceNetwork: forceNetwork))
                }
            }
            for await (index, fetched) in group {
                slots[index] = fetched
            }
        }
        let covered = Set(entries.map {
            BundleID.normalized($0.app.bundleIdentifier)
        })
        let installed = installedApps
        let favorites = favoriteBundleIDs
        let ignored = ignoredVersions
        let hidden = hiddenBundleIDs
        let origins = installOrigins
        let built = await Task.detached(priority: .utility) {
            Self.buildEntries(
                slots: slots,
                slotErrors: Array(repeating: nil, count: slots.count),
                installedApps: installed,
                favorites: favorites, ignored: ignored, hidden: hidden,
                origins: origins)
        }.value
        var bestByID: [String: AppEntry] = [:]
        for entry in built.entries where entry.isInstalled
            && entry.updateInfo != nil
            && !covered.contains(
                BundleID.normalized(entry.app.bundleIdentifier)) {
            let id = BundleID.normalized(entry.app.bundleIdentifier)
            if let existing = bestByID[id],
               VersionComparator.compare(
                   entry.latestVersion?.version ?? "",
                   existing.latestVersion?.version ?? "")
                   != .orderedDescending {
                continue
            }
            bestByID[id] = entry
        }
        let hints = Array(bestByID.values)
            .sorted { $0.app.name < $1.app.name }
        if hints != aggregateEntries { aggregateEntries = hints }
        reconcileAggregateHints()
        DiagnosticsLog.record("aggregate hints=\(hints.count)")
    }

    /// Foreground check: avoid refetching sources on every scene
    /// activation (network only; the installed scan is never throttled).
    func loadIfStale(minInterval: TimeInterval = 10 * 60) async {
        if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < minInterval, !entries.isEmpty {
            return
        }
        await load()
    }

    // MARK: Installed-only refresh / pending install

    private func applyDiscovery(_ discovery: LiveContainerDiscovery.Result) {
        scannedInstalledCount = discovery.scannedInstalledCount
        installedFromOfficialAPI = discovery.installedFromOfficialAPI
        appGroupPath = discovery.appGroupPath
        scanLocations = discovery.scanLocations
        installedApps = discovery.installedApps
    }

    /// Re-match existing entries against the current installed list,
    /// preserving entry order and ids. Runs off-main; assigns only
    /// when something actually changed.
    private func rematchEntries() async {
        let current = entries
        let installed = installedApps
        let origins = installOrigins
        let rematched = await Task.detached(priority: .userInitiated) {
            () -> [AppEntry] in
            let installedByID = InstalledAppMatching.index(installed)
            return current.map { entry in
                var entry = entry
                entry.installed = InstalledAppMatching.match(
                    sourceBundleIdentifier: entry.app.bundleIdentifier,
                    in: installedByID)
                entry.originMatch = OriginMatch.match(
                    origins[BundleID.normalized(
                        entry.app.bundleIdentifier)],
                    source: SourceURLNormalizer.normalized(entry.sourceURL),
                    repo: entry.githubRepo,
                    version: entry.installed?.version,
                    build: entry.installed?.buildVersion)
                return entry
            }
        }.value
        assignEntries(rematched)
    }

    /// Cheap local re-scan of installed apps only: no source refetch.
    /// Updates installed state/diagnostics and re-matches entries, so an
    /// app LiveContainer just installed/updated drops out of the update
    /// list (and into 已安装） without a manual refresh.
    func refreshInstalledOnly() async {
        // Filesystem scan off the main actor; publish back on main.
        let discovery = await Task.detached(priority: .userInitiated) {
            LiveContainerDiscovery.discover()
        }.value
        applyDiscovery(discovery)
        await rematchEntries()
        reconcileAggregateHints()
        HistoryStore.shared.recordInstalled(
            installedApps: installedApps, entries: entries)
        clearPendingInstallIfSatisfied()
    }

    /// Record an install/update launched from this app and start polling
    /// the installed scan. Polling also covers multitask mode, where this
    /// scene stays active while LiveContainer installs beside it.
    func noteInstallLaunched(bundleIdentifier: String,
                             expectedVersion: String?,
                             expectedBuildVersion: String? = nil,
                             exactVersionMatch: Bool = false,
                             originSource: String? = nil,
                             originRepo: String? = nil) {
        pendingInstall = PendingInstall(
            bundleIdentifier: bundleIdentifier,
            expectedVersion: expectedVersion,
            expectedBuildVersion: expectedBuildVersion,
            exactVersionMatch: exactVersionMatch,
            originSource: originSource, originRepo: originRepo)
        pendingInstall?.baseline = Set(
            stamps(for: pendingInstall!.bundleIdentifier).keys)
        startPendingPolling(delays: [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 3, 5, 10, 15, 15])
    }

    /// Scene became active: always re-scan installed apps (returning from
    /// LiveContainer after an install must not wait out the 10-minute source
    /// throttle), keep polling briefly if an install is pending, then do
    /// the throttled source refetch.
    func handleSceneBecameActive() async {
        // Cold launch: load() is already running discovery + refresh;
        // a second scan here only competes with it.
        guard !isLoading else { return }
        await refreshInstalledOnly()
        if pendingInstall != nil {
            startPendingPolling(delays: [2, 3, 5, 10])
        }
        await loadIfStale()
    }

    private func startPendingPolling(delays: [UInt64]) {
        pendingPollTask?.cancel()
        pendingPollTask = Task { @MainActor [weak self] in
            for delay in delays {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled, let self,
                      self.pendingInstall != nil else { return }
                await self.refreshInstalledOnly()
                if self.pendingInstall == nil { return }
            }
            // ~60s without completion: stop polling, but keep the
            // pending record (15 min, see clearPendingInstallIfSatisfied)
            // so a slow install still records its origin when the
            // user returns; foreground re-scans unconditionally.
            self?.pendingPollTask = nil
        }
    }

    /// Bundle directory stamps keyed by path|inode. LiveContainer
    /// deletes the old bundle directory and moves the new one in
    /// on overwrite, so a stamp outside the launch baseline is
    /// the only reliable "install landed" signal: version checks
    /// cannot tell a same-version source switch from no install,
    /// and another source's lower version must not settle it.
    private func stamps(for id: String) -> [String: InstalledApp] {
        var result: [String: InstalledApp] = [:]
        for app in installedApps where app.allBundleIdentifiers
            .contains(where: { BundleID.normalized($0) == id }) {
            let attrs = try? FileManager.default
                .attributesOfItem(atPath: app.bundlePath)
            if let inode = attrs?[.systemFileNumber] {
                result["\(app.bundlePath)|\(inode)"] = app
            }
        }
        return result
    }

    private func clearPendingInstallIfSatisfied() {
        guard let pendingInstall else { return }
        if Date().timeIntervalSince(pendingInstall.launchedAt) > 15 * 60 {
            self.pendingInstall = nil
            return
        }
        let installed = stamps(for: pendingInstall.bundleIdentifier)
            .first(where: {
                !pendingInstall.baseline.contains($0.key)
            })?.value
        if let installed {
            // Scan confirmed the install landed: only now record
            // its origin, with the scanned version/build. Taps,
            // cancels and failures never write it.
            if let source = pendingInstall.originSource,
               let version = installed.version {
                installOrigins[pendingInstall.bundleIdentifier] =
                    InstallOrigin(
                        source: SourceURLNormalizer.normalized(source),
                        repo: pendingInstall.originRepo,
                        installedVersion: version,
                        installedBuild: installed.buildVersion)
                persistOrigins()
                applyEntryPreferences()
            }
            DownloadManager.shared.clearReady(
                pendingInstall.bundleIdentifier)
            self.pendingInstall = nil
            pendingPollTask?.cancel()
            pendingPollTask = nil
        }
    }

    // MARK: History recording

    /// Snapshot current sources + scan-confirmed installs into
    /// history. Called after loads and installed-only refreshes;
    /// tapping Install alone never records anything.
    private func recordHistory() {
        var nameByURL: [String: String] = [:]
        for entry in entries {
            let key = SourceURLNormalizer.normalized(entry.sourceURL)
            if nameByURL[key] == nil { nameByURL[key] = entry.sourceName }
        }
        HistoryStore.shared.recordSources(sourceURLs.map { url in
            (name: nameByURL[SourceURLNormalizer.normalized(url)]
                ?? sourceNameByURL[SourceURLNormalizer.normalized(url)] ?? "",
             url: url)
        })
        HistoryStore.shared.recordInstalled(
            installedApps: installedApps, entries: entries)
    }

    // MARK: Managed sources

    static func deduped(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter {
            seen.insert(SourceURLNormalizer.normalized($0)).inserted
        }
    }

    /// Add a source to the managed list and enable it. Restoring
    /// history sources must re-enable defaults that were seeded
    /// disabled, not leave them off or duplicate them.
    func addManualSource(_ url: URL, reload: Bool = true) async {
        HistoryStore.shared.noteSourceExplicitlyAdded(url)
        var managed = Self.deduped(
            LiveContainerDiscovery.managedSourceURLs)
        if !SourceURLNormalizer.contains(managed, url) {
            managed.append(url)
        }
        LiveContainerDiscovery.managedSourceURLs = managed
        var disabled = LiveContainerDiscovery.disabledSourceURLs
        let key = SourceURLNormalizer.normalized(url)
        disabled = disabled.filter {
            SourceURLNormalizer.normalized($0) != key
        }
        LiveContainerDiscovery.disabledSourceURLs = disabled
        disabledSourceURLs = disabled
        if reload { await load() }
    }

    func addSourcesBatch(_ urls: [URL]) async {
        for url in urls {
            await addManualSource(url, reload: false)
        }
        await load()
    }

    func removeManagedSource(_ url: URL) async {
        let key = SourceURLNormalizer.normalized(url)
        LiveContainerDiscovery.managedSourceURLs =
            LiveContainerDiscovery.managedSourceURLs.filter {
                SourceURLNormalizer.normalized($0) != key
            }
        var disabled = LiveContainerDiscovery.disabledSourceURLs
        disabled = disabled.filter {
            SourceURLNormalizer.normalized($0) != key
        }
        LiveContainerDiscovery.disabledSourceURLs = disabled
        disabledSourceURLs = disabled
        await load()
    }

    var managedSourceURLs: [URL] { LiveContainerDiscovery.managedSourceURLs }

    /// Merge LiveContainer's native source list into the managed
    /// list, deduped by normalized URL. Returns how many were added.
    func importNativeSources() async -> Int {
        let native = LiveContainerDiscovery.hostSourceURLs() ?? []
        var managed = Self.deduped(LiveContainerDiscovery.managedSourceURLs)
        var added = 0
        for url in native where !SourceURLNormalizer.contains(managed, url) {
            HistoryStore.shared.noteSourceExplicitlyAdded(url)
            managed.append(url)
            added += 1
        }
        if added > 0 {
            LiveContainerDiscovery.managedSourceURLs = managed
            await load()
        }
        return added
    }

    /// Re-add any missing default sources. Returns count added.
    func restoreDefaultSources() async -> Int {
        var managed = Self.deduped(LiveContainerDiscovery.managedSourceURLs)
        var disabled = LiveContainerDiscovery.disabledSourceURLs
        var added = 0
        for url in LiveContainerDiscovery.defaultSourceURLs
        where !SourceURLNormalizer.contains(managed, url) {
            HistoryStore.shared.noteSourceExplicitlyAdded(url)
            managed.append(url)
            disabled.insert(url.absoluteString)
            added += 1
        }
        if added > 0 {
            LiveContainerDiscovery.managedSourceURLs = managed
            LiveContainerDiscovery.disabledSourceURLs = disabled
            disabledSourceURLs = disabled
            await load()
        }
        return added
    }

    func setSourceEnabled(_ url: URL, enabled: Bool) async {
        var disabled = LiveContainerDiscovery.disabledSourceURLs
        let key = SourceURLNormalizer.normalized(url)
        disabled = disabled.filter {
            SourceURLNormalizer.normalized($0) != key
        }
        if !enabled { disabled.insert(url.absoluteString) }
        LiveContainerDiscovery.disabledSourceURLs = disabled
        disabledSourceURLs = disabled
        await load()
    }

}
