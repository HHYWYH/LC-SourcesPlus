import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Source URL normalization

/// LiveContainer may rewrite a source URL when it stores it (trailing
/// slash, host casing, percent-encoding), so identity comparisons for
/// "did the deep link land?" go through this normalization on both sides.
enum SourceURLNormalizer {
    static func normalized(_ url: URL) -> String {
        normalized(url.absoluteString)
    }

    static func normalized(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded = value.removingPercentEncoding {
            value = decoded
        }
        if var components = URLComponents(string: value),
           let scheme = components.scheme?.lowercased() {
            components.scheme = scheme
            components.host = components.host?.lowercased()
            if (scheme == "http" && components.port == 80)
                || (scheme == "https" && components.port == 443) {
                components.port = nil
            }
            value = components.string ?? value
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    static func contains(_ urls: [URL], _ target: URL) -> Bool {
        let wanted = normalized(target)
        return urls.contains { normalized($0) == wanted }
    }
}

// MARK: - History records

struct HistorySourceRecord: Codable, Identifiable, Equatable {
    var name: String
    var url: String
    var id: String { SourceURLNormalizer.normalized(url) }
}

struct HistoryAppRecord: Codable, Identifiable, Equatable {
    var bundleIdentifier: String
    var name: String
    var version: String
    var sourceName: String = ""
    var sourceURL: String = ""
    var downloadURL: String = ""
    // Display-only extras (not exported; re-fetched from sources).
    var iconURL: String = ""
    var developerName: String = ""
    var shortDescription: String = ""
    var id: String { BundleID.normalized(bundleIdentifier) }
}

/// Compact backup file: short keys, positional arrays, no pretty
/// printing. Icons/screenshots are deliberately omitted — they are
/// re-fetched from the sources after import.
struct HistoryBackup: Codable {
    var v: Int = 1
    /// [name, sourceURL]
    var s: [[String]] = []
    /// [bundleID, name, version, sourceURL, downloadURL]
    var a: [[String]] = []
    /// Built-in plugin source enabled. Optional so backups
    /// from older versions (field absent) restore as enabled;
    /// older versions ignore the unknown key.
    var p: Bool?
    /// Hidden apps: [bundleID, name]. Optional for old backups.
    var h: [[String]]?
    /// Install origins: [bundleID, sourceURL, repo, version, build].
    /// Optional for old backups; without it every installed app is
    /// origin-unknown after a device change.
    var o: [[String]]?
}

// MARK: - History store

/// History of every source ever added and every app ever confirmed
/// installed (by scanning, never by merely tapping Install). Records
/// persist after the app/source is removed, until the user deletes
/// them; deletions are blacklisted so the next scan does not silently
/// re-add them. Persisted in AppDefaults.store.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var sources: [HistorySourceRecord] = []
    @Published private(set) var apps: [HistoryAppRecord] = []
    /// Deleted install records, kept whole so the blacklist is visible
    /// and restorable instead of a hidden set of bundle IDs.
    @Published private(set) var blacklistedApps: [HistoryAppRecord] = []

    private var deletedSourceKeys: Set<String> = []

    /// Bundle IDs purged from the blacklist ("彻底删除"): every
    /// record is gone and the app is back to unrecorded, as if it
    /// had never been installed. While it is still installed, scans
    /// must not immediately re-record it; once a scan finds it gone
    /// (uninstalled), the suppression clears itself, so a later
    /// reinstall is recorded like a first install. Re-importing a
    /// backup also clears the suppression.
    private var purgedBundleIDs: Set<String> = []

    /// Bundle IDs a scan must not re-add to install history:
    /// visible blacklist records plus purged ones.
    private var deletedBundleIDs: Set<String> {
        Set(blacklistedApps.map(\.id)).union(purgedBundleIDs)
    }

    private static let sourcesKey = "HistorySourcesV1"
    private static let appsKey = "HistoryAppsV1"
    private static let deletedSourcesKey = "HistoryDeletedSourcesV1"
    private static let deletedAppsKey = "HistoryDeletedAppsV1"
    private static let blacklistedAppsKey = "HistoryBlacklistedAppsV1"
    private static let purgedAppsKey = "HistoryPurgedAppsV1"

    private init() {
        let defaults = AppDefaults.store
        if let data = defaults.data(forKey: Self.sourcesKey) {
            sources = (try? JSONDecoder().decode(
                [HistorySourceRecord].self, from: data)) ?? []
        }
        if let data = defaults.data(forKey: Self.appsKey) {
            apps = (try? JSONDecoder().decode(
                [HistoryAppRecord].self, from: data)) ?? []
        }
        deletedSourceKeys = Set(
            defaults.stringArray(forKey: Self.deletedSourcesKey) ?? [])
        if let data = defaults.data(forKey: Self.blacklistedAppsKey) {
            blacklistedApps = (try? JSONDecoder().decode(
                [HistoryAppRecord].self, from: data)) ?? []
        }
        purgedBundleIDs = Set(
            defaults.stringArray(forKey: Self.purgedAppsKey) ?? [])
        // Migrate the pre-blacklist-list format, which stored only
        // bundle IDs: they become placeholder records (name = bundle
        // ID) that a scan enriches if the app is still installed.
        // Purged IDs are in that legacy list too (kept in sync) but
        // must not come back as visible blacklist cards.
        let known = deletedBundleIDs
        var migrated = false
        for id in defaults.stringArray(forKey: Self.deletedAppsKey) ?? []
        where !known.contains(id) {
            blacklistedApps.append(HistoryAppRecord(
                bundleIdentifier: id, name: id, version: ""))
            migrated = true
        }
        sortBlacklistedApps()
        if migrated { persist() }
    }

    private func persist() {
        let defaults = AppDefaults.store
        if let data = try? JSONEncoder().encode(sources) {
            defaults.set(data, forKey: Self.sourcesKey)
        }
        if let data = try? JSONEncoder().encode(apps) {
            defaults.set(data, forKey: Self.appsKey)
        }
        if let data = try? JSONEncoder().encode(blacklistedApps) {
            defaults.set(data, forKey: Self.blacklistedAppsKey)
        }
        defaults.set(Array(deletedSourceKeys).sorted(),
                     forKey: Self.deletedSourcesKey)
        defaults.set(Array(purgedBundleIDs).sorted(),
                     forKey: Self.purgedAppsKey)
        // Kept in sync for downgrade compatibility with builds that
        // only knew the ID-only blacklist.
        defaults.set(Array(deletedBundleIDs).sorted(),
                     forKey: Self.deletedAppsKey)
    }

    // MARK: Recording

    /// Record sources that are (or were just) added. A real source
    /// name learned later replaces a placeholder host name.
    func recordSources(_ items: [(name: String, url: URL)]) {
        var changed = false
        for item in items {
            let key = SourceURLNormalizer.normalized(item.url)
            guard !deletedSourceKeys.contains(key) else { continue }
            let name = item.name.isEmpty
                ? (item.url.host ?? item.url.absoluteString) : item.name
            if let index = sources.firstIndex(where: { $0.id == key }) {
                if sources[index].name != name,
                   sources[index].name == (item.url.host ?? "") {
                    sources[index].name = name
                    changed = true
                }
            } else {
                sources.append(HistorySourceRecord(
                    name: name, url: item.url.absoluteString))
                changed = true
            }
        }
        if changed {
            sources.sort {
                $0.name.localizedCaseInsensitiveCompare($1.name)
                    == .orderedAscending
            }
            persist()
        }
    }

    /// Stored display name for a source URL, if history knows it
    /// (backup import carries names, so restored sources show
    /// their name before first fetch).
    func sourceName(for url: URL) -> String? {
        let key = SourceURLNormalizer.normalized(url)
        guard let record = sources.first(where: { $0.id == key }),
              record.name != (url.host ?? "") else { return nil }
        return record.name
    }

    /// Explicitly (re-)adding a source clears any deletion blacklist.
    func noteSourceExplicitlyAdded(_ url: URL) {
        if deletedSourceKeys.remove(
            SourceURLNormalizer.normalized(url)) != nil {
            persist()
        }
        recordSources([(name: "", url: url)])
    }

    /// Record apps a scan confirmed installed. Matching source entries
    /// supply the source/download/icon data used for display and for
    /// one-tap reinstall; apps from no known source are still kept.
    func recordInstalled(installedApps: [InstalledApp], entries: [AppEntry]) {
        var entryByID: [String: AppEntry] = [:]
        for entry in entries {
            let key = BundleID.normalized(entry.app.bundleIdentifier)
            if entryByID[key] == nil { entryByID[key] = entry }
        }
        var changed = false
        // Purged ("彻底删除") apps return to unrecorded: suppression
        // lasts only while the app is still installed. Once a scan
        // no longer finds it, clear the suppression so a later
        // reinstall is recorded like a first install.
        if !purgedBundleIDs.isEmpty {
            var installedKeys: Set<String> = []
            for installed in installedApps {
                installedKeys.insert(
                    BundleID.normalized(installed.bundleIdentifier))
                for id in installed.allBundleIdentifiers {
                    installedKeys.insert(BundleID.normalized(id))
                }
            }
            let stillInstalled = purgedBundleIDs.intersection(installedKeys)
            if stillInstalled != purgedBundleIDs {
                purgedBundleIDs = stillInstalled
                changed = true
            }
        }
        let blacklisted = deletedBundleIDs
        for installed in installedApps {
            let key = BundleID.normalized(installed.bundleIdentifier)
            guard !key.isEmpty else { continue }
            let entry = installed.allBundleIdentifiers
                .lazy
                .compactMap { entryByID[BundleID.normalized($0)] }
                .first
                // Source metadata may carry a wrong bundle ID; fall
                // back to an exact name match for icon/download data.
                ?? BundleIDAliases.source(
                    forActual: installed.bundleIdentifier)
                    .flatMap { entryByID[BundleID.normalized($0)] }
                ?? entries.first {
                    $0.app.name.caseInsensitiveCompare(installed.name)
                        == .orderedSame
                }
            var record = HistoryAppRecord(
                bundleIdentifier: installed.bundleIdentifier,
                name: entry?.app.name ?? installed.name,
                version: installed.version ?? entry?.latestVersion?.version ?? "",
                sourceName: entry?.sourceName ?? "",
                sourceURL: entry?.sourceURL.absoluteString ?? "",
                downloadURL: entry?.downloadURL?.absoluteString ?? "",
                iconURL: entry?.iconURL?.absoluteString ?? "",
                developerName: entry?.app.developerName ?? "",
                shortDescription: entry?.shortDescription ?? "")
            if blacklisted.contains(key) {
                // Never re-add to install history, but keep the
                // blacklist record itself current (name/icon/version)
                // so the user can recognize what they deleted. This
                // also enriches migrated ID-only placeholders.
                if let index = blacklistedApps.firstIndex(
                    where: { $0.id == key }) {
                    let merged = Self.merged(record, keeping: blacklistedApps[index])
                    if merged != blacklistedApps[index] {
                        blacklistedApps[index] = merged
                        changed = true
                    }
                }
                continue
            }
            if let index = apps.firstIndex(where: { $0.id == key }) {
                let merged = Self.merged(record, keeping: apps[index])
                if merged != apps[index] {
                    apps[index] = merged
                    changed = true
                }
            } else {
                apps.append(record)
                changed = true
            }
        }
        if changed {
            sortApps()
            sortBlacklistedApps()
            persist()
        }
    }

    /// Keep previously learned source/download data when the current
    /// scan has no matching entry. A placeholder name (the bundle ID
    /// itself, from a migrated ID-only blacklist entry) never wins
    /// over a real name.
    private static func merged(_ record: HistoryAppRecord,
                               keeping old: HistoryAppRecord)
        -> HistoryAppRecord {
        var record = record
        if record.name == record.id, old.name != old.id {
            record.name = old.name
        }
        if record.version.isEmpty { record.version = old.version }
        if record.sourceURL.isEmpty { record.sourceURL = old.sourceURL }
        if record.sourceName.isEmpty { record.sourceName = old.sourceName }
        if record.downloadURL.isEmpty { record.downloadURL = old.downloadURL }
        if record.iconURL.isEmpty { record.iconURL = old.iconURL }
        if record.developerName.isEmpty {
            record.developerName = old.developerName
        }
        if record.shortDescription.isEmpty {
            record.shortDescription = old.shortDescription
        }
        return record
    }

    private func sortApps() {
        apps.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name)
                == .orderedAscending
        }
    }

    private func sortBlacklistedApps() {
        blacklistedApps.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name)
                == .orderedAscending
        }
    }

    // MARK: Deletion (blacklisted against scan re-adding)

    func deleteSource(_ record: HistorySourceRecord) {
        sources.removeAll { $0.id == record.id }
        deletedSourceKeys.insert(record.id)
        persist()
    }

    /// Deleting moves the whole record to the blacklist, so it stays
    /// visible and restorable; scans skip it until restored.
    func deleteApp(_ record: HistoryAppRecord) {
        apps.removeAll { $0.id == record.id }
        blacklistedApps.removeAll { $0.id == record.id }
        blacklistedApps.append(record)
        sortBlacklistedApps()
        persist()
    }

    func deleteAllApps() {
        for record in apps {
            blacklistedApps.removeAll { $0.id == record.id }
            blacklistedApps.append(record)
        }
        apps = []
        sortBlacklistedApps()
        persist()
    }

    /// Cancel the blacklist for one record: it returns to install
    /// history as-is (installed or not), and scans may update it
    /// again from then on.
    func restoreApp(_ record: HistoryAppRecord) {
        blacklistedApps.removeAll { $0.id == record.id }
        if !apps.contains(where: { $0.id == record.id }) {
            apps.append(record)
            sortApps()
        }
        persist()
    }

    func restoreAllBlacklistedApps() {
        for record in blacklistedApps
        where !apps.contains(where: { $0.id == record.id }) {
            apps.append(record)
        }
        blacklistedApps = []
        sortApps()
        persist()
    }

    /// Purge one blacklisted record back to unrecorded: the card
    /// leaves the blacklist and any install-history record goes
    /// too. The bundle ID stays suppressed only while the app is
    /// still installed, so it is not immediately re-recorded; a
    /// scan that finds it uninstalled clears the suppression.
    func purgeApp(_ record: HistoryAppRecord) {
        blacklistedApps.removeAll { $0.id == record.id }
        apps.removeAll { $0.id == record.id }
        purgedBundleIDs.insert(record.id)
        persist()
    }

    // MARK: Export / import

    func exportData() -> Data {
        let backup = HistoryBackup(
            v: 1,
            s: sources.map { [$0.name, $0.url] },
            a: apps.map { [$0.bundleIdentifier, $0.name, $0.version,
                           $0.sourceURL, $0.downloadURL] },
            p: PluginCatalogStore.shared.pluginSourceEnabled,
            h: AppState.shared.hiddenBackupRows,
            o: AppState.shared.originBackupRows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return (try? encoder.encode(backup)) ?? Data()
    }

    /// Merge a backup file into history. Imported records clear their
    /// deletion blacklist (the user explicitly brought them back).
    /// Returns how many source/app records the file contained.
    @discardableResult
    func importData(_ data: Data) throws -> (sources: Int, apps: Int) {
        let backup = try JSONDecoder().decode(HistoryBackup.self, from: data)
        for row in backup.s where row.count >= 2 {
            let key = SourceURLNormalizer.normalized(row[1])
            deletedSourceKeys.remove(key)
            if let index = sources.firstIndex(where: { $0.id == key }) {
                if sources[index].name == (URL(string: row[1])?.host ?? ""),
                   !row[0].isEmpty {
                    sources[index].name = row[0]
                }
            } else {
                sources.append(HistorySourceRecord(name: row[0], url: row[1]))
            }
        }
        for row in backup.a where row.count >= 3 {
            let key = BundleID.normalized(row[0])
            blacklistedApps.removeAll { $0.id == key }
            purgedBundleIDs.remove(key)
            if !apps.contains(where: { $0.id == key }) {
                apps.append(HistoryAppRecord(
                    bundleIdentifier: row[0], name: row[1], version: row[2],
                    sourceURL: row.count > 3 ? row[3] : "",
                    downloadURL: row.count > 4 ? row[4] : ""))
            }
        }
        if let hidden = backup.h {
            AppState.shared.importHidden(hidden)
        }
        if let origins = backup.o {
            AppState.shared.importOrigins(origins)
        }
        if let pluginSourceEnabled = backup.p {
            PluginCatalogStore.shared
                .setPluginSourceEnabled(pluginSourceEnabled)
        }
        sources.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name)
                == .orderedAscending
        }
        apps.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name)
                == .orderedAscending
        }
        persist()
        return (backup.s.count, backup.a.count)
    }

    // MARK: Sequential reinstall queue

    enum ReinstallDecision { case skip, retry, stop }

    @Published private(set) var isReinstalling = false
    @Published private(set) var reinstallStatus: String?
    /// Overall queue progress 0...1 while reinstalling.
    @Published private(set) var reinstallProgress: Double?
    /// True when the queue is paused on a timeout/failure and waiting
    /// for the user to choose skip / retry / stop.
    @Published private(set) var reinstallAwaitingDecision = false

    private var reinstallTask: Task<Void, Never>?
    private var decisionContinuation: CheckedContinuation<ReinstallDecision, Never>?
    private var launchFailed = false
    /// Bundle id the queue is currently downloading/installing, so
    /// stop/skip can cancel its DownloadManager task (dylib).
    private(set) var currentReinstallID: String?

    /// Reinstall records one at a time. LiveContainer ignores a new
    /// install request while one is already running, so each next
    /// launch waits until a scan confirms the previous app installed
    /// (or the user skips/retries after a timeout).
    func startReinstall(_ records: [HistoryAppRecord]) {
        guard !isReinstalling, !records.isEmpty else { return }
        isReinstalling = true
        reinstallProgress = 0
        reinstallTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runReinstallQueue(records)
            self.isReinstalling = false
            self.reinstallProgress = nil
            self.reinstallAwaitingDecision = false
            self.reinstallTask = nil
        }
    }

    func reinstallDecision(_ decision: ReinstallDecision) {
        decisionContinuation?.resume(returning: decision)
        decisionContinuation = nil
    }

    func stopReinstall() {
        if reinstallAwaitingDecision {
            reinstallDecision(.stop)
        } else {
            if let currentReinstallID {
                DownloadManager.shared.cancel(currentReinstallID)
            }
            reinstallTask?.cancel()
            isReinstalling = false
            reinstallProgress = nil
            reinstallStatus = nil
        }
    }

    private func runReinstallQueue(_ records: [HistoryAppRecord]) async {
        let state = AppState.shared
        for (offset, record) in records.enumerated() {
            if Task.isCancelled { break }
            // Prefer the source's current latest download link; the
            // recorded link is only a fallback.
            let entry = state.entries.first {
                BundleID.normalized($0.app.bundleIdentifier) == record.id
            }
            let downloadURL = entry?.downloadURL
                ?? URL(string: record.downloadURL)
            let expectedVersion = entry?.latestVersion?.version
                ?? (record.version.isEmpty ? nil : record.version)
            guard let downloadURL else {
                reinstallStatus = L10n.t(
                    "跳过 \(record.name)：没有可用下载链接（\(offset + 1)/\(records.count)）",
                    "Skipped \(record.name): no download link (\(offset + 1)/\(records.count))")
                continue
            }
            if isSatisfied(record: record, expectedVersion: expectedVersion,
                           state: state) {
                reinstallStatus = L10n.t(
                    "\(record.name) 已安装，跳过（\(offset + 1)/\(records.count)）",
                    "\(record.name) already installed, skipped (\(offset + 1)/\(records.count))")
                continue
            }

            var attempt = 0
            attemptLoop: while true {
                attempt += 1
                launchFailed = false
                reinstallAwaitingDecision = false
                currentReinstallID = record.bundleIdentifier
                reinstallProgress = Double(offset) / Double(records.count)
                reinstallStatus = L10n.t(
                    "正在重装 \(record.name)（\(offset + 1)/\(records.count)）…",
                    "Reinstalling \(record.name) (\(offset + 1)/\(records.count))…")
                // dylib: DownloadManager downloads first; the
                // install note + 240s timeout start at file
                // handoff to LC, not at download start. Retry
                // after a timeout re-hands the ready file; retry
                // after a download failure re-downloads.
                var handedOffAt: Date?
                InstallFlow.start(
                    bundleIdentifier: record.bundleIdentifier,
                    downloadURL: downloadURL,
                    noteLaunched: {
                        handedOffAt = Date()
                        state.noteInstallLaunched(
                            bundleIdentifier: record.bundleIdentifier,
                            expectedVersion: expectedVersion,
                            originSource: record.sourceURL.isEmpty
                                ? nil : record.sourceURL,
                            originRepo: AppEntry.githubRepo(
                                from: record.downloadURL))
                    },
                    onFailure: { [weak self] in
                        Task { @MainActor in self?.launchFailed = true }
                    },
                    toggleCancel: false)
                // Poll: download phase (dylib), then scan-confirm
                // installation until satisfied, launch/download
                // failure, or the post-handoff timeout.
                var satisfied = false
                var downloadFailed = false
                while true {
                    if Task.isCancelled { return }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    switch DownloadManager.shared.phase(
                        for: record.bundleIdentifier) {
                    case .downloading(let fraction):
                        reinstallProgress =
                            (Double(offset) + fraction) / Double(records.count)
                        reinstallStatus = fraction > 0
                            ? L10n.t(
                                "正在下载 \(record.name) \(Int(fraction * 100))%（\(offset + 1)/\(records.count)）…",
                                "Downloading \(record.name) \(Int(fraction * 100))% (\(offset + 1)/\(records.count))…")
                            : L10n.t(
                                "正在下载 \(record.name)（\(offset + 1)/\(records.count)）…",
                                "Downloading \(record.name) (\(offset + 1)/\(records.count))…")
                        continue
                    case .failed:
                        downloadFailed = true
                    case .ready:
                        // Finished while app inactive: hand off now.
                        if handedOffAt == nil {
                            DownloadManager.shared.install(
                                record.bundleIdentifier)
                        }
                    case nil:
                        // Cancelled or expired before handoff:
                        // surface retry/skip instead of waiting forever.
                        if handedOffAt == nil { downloadFailed = true }
                    }
                    if downloadFailed { break }
                    await state.refreshInstalledOnly()
                    if isSatisfied(record: record,
                                   expectedVersion: expectedVersion,
                                   state: state) {
                        satisfied = true
                        break
                    }
                    if launchFailed { break }
                    if let handedOffAt,
                       Date() > handedOffAt.addingTimeInterval(240) {
                        break
                    }
                }
                if satisfied { break attemptLoop }
                if Task.isCancelled { return }
                reinstallStatus = downloadFailed
                    ? L10n.t("\(record.name) 下载失败，可重试或跳过",
                             "Download of \(record.name) failed; retry or skip")
                    : launchFailed
                    ? L10n.t("未能调起 \(record.name) 的安装，可重试或跳过",
                             "Couldn't start installing \(record.name); retry or skip")
                    : L10n.t("\(record.name) 等待安装超时（可能还在下载或等待确认），可继续等待重试或跳过",
                             "Timed out waiting for \(record.name) (still downloading or awaiting confirmation); retry to keep waiting, or skip")
                reinstallAwaitingDecision = true
                let decision = await withCheckedContinuation {
                    (continuation: CheckedContinuation<ReinstallDecision, Never>) in
                    decisionContinuation = continuation
                }
                reinstallAwaitingDecision = false
                switch decision {
                case .skip:
                    DownloadManager.shared.cancel(record.bundleIdentifier)
                    break attemptLoop
                case .retry: continue attemptLoop
                case .stop:
                    DownloadManager.shared.cancel(record.bundleIdentifier)
                    reinstallStatus = nil
                    return
                }
            }
        }
        reinstallStatus = L10n.t("重装队列已完成", "Reinstall queue finished")
    }

    private func isSatisfied(record: HistoryAppRecord,
                             expectedVersion: String?,
                             state: AppState) -> Bool {
        let installed = InstalledAppMatching.match(
            sourceBundleIdentifier: record.bundleIdentifier,
            in: InstalledAppMatching.index(state.installedApps))
        return PendingInstall(bundleIdentifier: record.bundleIdentifier,
                              expectedVersion: expectedVersion)
            .isSatisfied(by: installed)
    }
}

