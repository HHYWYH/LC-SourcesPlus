import Foundation
import SwiftUI

// MARK: - Diagnostics log (ring buffer)

/// Fixed-size ring of recent diagnostic events, persisted so a
/// screenshot after a failure still shows what happened. URLs
/// are stripped of query/fragment before recording: source URLs
/// can carry tokens and diagnostics get screenshotted/shared.
enum DiagnosticsLog {
    static let capacity = 200
    private static let key = "DiagnosticsLogRing"
    private static let lock = NSLock()

    static func sanitized(_ message: String) -> String {
        // Drop query/fragment from any URL-looking token.
        message.split(separator: " ").map { token in
            guard token.contains("://") else { return String(token) }
            var text = String(token)
            if let cut = text.firstIndex(where: { $0 == "?" || $0 == "#" }) {
                text = String(text[..<cut])
            }
            return text
        }.joined(separator: " ")
    }

    static func record(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(sanitized(message))"
        lock.lock(); defer { lock.unlock() }
        var lines = AppDefaults.store.stringArray(forKey: key) ?? []
        lines.append(line)
        if lines.count > capacity {
            lines.removeFirst(lines.count - capacity)
        }
        AppDefaults.store.set(lines, forKey: key)
    }

    static var lines: [String] {
        lock.lock(); defer { lock.unlock() }
        return AppDefaults.store.stringArray(forKey: key) ?? []
    }

    static func clear() {
        lock.lock(); defer { lock.unlock() }
        AppDefaults.store.removeObject(forKey: key)
    }

    /// Human-readable rate-limit reset from GitHub headers
    /// (`x-ratelimit-reset` epoch seconds, or `Retry-After`).
    static func rateLimitResetText(headers: [AnyHashable: Any]) -> String? {
        func value(_ name: String) -> String? {
            for (k, v) in headers
            where String(describing: k).lowercased() == name {
                return String(describing: v)
            }
            return nil
        }
        if let raw = value("x-ratelimit-reset"), let epoch = Double(raw) {
            let date = Date(timeIntervalSince1970: epoch)
            return ISO8601DateFormatter().string(from: date)
        }
        if let raw = value("retry-after"), let seconds = Double(raw) {
            let date = Date().addingTimeInterval(seconds)
            return ISO8601DateFormatter().string(from: date)
        }
        return nil
    }
}

// MARK: - Safe mode (crash-loop guard)

/// Two consecutive launches that never finished initializing
/// drop the next launch into safe mode: only Manage Sources,
/// diagnostics and "restore normal startup" remain; network
/// refresh, plugin scanning and the install hook stay off.
/// One unfinished launch is not enough: LiveContainer ending
/// the process to open a guest looks identical to a crash.
enum SafeMode {
    private static let key = "UnfinishedLaunches"
    private(set) static var isActive = false

    /// Call once per process start. Returns true = safe mode.
    @discardableResult
    static func begin() -> Bool {
        let n = AppDefaults.store.integer(forKey: key)
        AppDefaults.store.set(n + 1, forKey: key)
        isActive = n >= 2
        if isActive {
            DiagnosticsLog.record("safe mode entered after \(n) unfinished launches")
        }
        return isActive
    }

    /// First load finished (or app backgrounded cleanly).
    static func succeeded() {
        guard !isActive else { return }
        AppDefaults.store.set(0, forKey: key)
    }

    static func restoreNormalStartup() {
        AppDefaults.store.set(0, forKey: key)
        DiagnosticsLog.record("safe mode cleared by user; restart LiveContainer")
    }
}

struct SafeModeView: View {
    @State private var showingManageSources = false
    @State private var showingDiagnostics = false
    @State private var restored = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L10n.t("源+ 上次启动未完成，已进入安全模式。网络刷新、插件扫描和安装功能已停用。",
                                "Sources+ did not finish starting last time, so safe mode is on. Network refresh, plugin scanning and install features are disabled."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button(L10n.t("管理源", "Manage Sources")) {
                        showingManageSources = true
                    }
                    Button(L10n.t("诊断信息", "Diagnostics")) {
                        showingDiagnostics = true
                    }
                    Button(L10n.t("恢复正常启动", "Restore Normal Startup")) {
                        SafeMode.restoreNormalStartup()
                        restored = true
                    }
                    if restored {
                        Text(L10n.t("已恢复，请重启 LiveContainer 后重新进入源+。",
                                    "Restored. Restart LiveContainer, then open Sources+ again."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(L10n.t("源+ 安全模式", "Sources+ Safe Mode"))
            .sheet(isPresented: $showingManageSources) {
                ManageSourcesView().environmentObject(AppState.shared)
            }
            .sheet(isPresented: $showingDiagnostics) {
                InstalledDiagnosticsView().environmentObject(AppState.shared)
            }
        }
    }
}

// MARK: - GitHub binding for unmatched installed apps

/// Where a candidate repository came from, most trusted first.
/// Candidates are derived locally from source data already on
/// device (GitHub release links in source JSON) or pasted by
/// the user; there is no anonymous Bundle-ID reverse search
/// (GitHub code search requires authentication).
enum GitHubBindingTrust: String, Codable, Sendable {
    case enabledSource
    case aggregateSource
    case manual

    var label: String {
        switch self {
        case .enabledSource:
            return L10n.t("启用源推出", "From enabled source")
        case .aggregateSource:
            return L10n.t("聚合源推出", "From aggregate source")
        case .manual:
            return L10n.t("手动粘贴", "Pasted manually")
        }
    }
}

struct GitHubBindingCandidate: Identifiable, Sendable, Equatable {
    var repo: String
    var trust: GitHubBindingTrust
    var id: String { repo }
}

enum GitHubBinding {
    private static let key = "GitHubBindings"

    /// "owner/repo" from a GitHub release download URL only:
    /// github.com/<owner>/<repo>/releases/...
    static func repo(fromReleaseURL url: URL?) -> String? {
        guard let url, url.host == "github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count > 2, parts[2] == "releases" else { return nil }
        return "\(parts[0])/\(parts[1])"
    }

    /// Candidate from one entry: repoURL first, then the
    /// latest version's release download link.
    static func candidate(from entry: AppEntry,
                          trust: GitHubBindingTrust)
        -> GitHubBindingCandidate? {
        if let repo = AppEntry.githubRepo(from: entry.app.repoURLString) {
            return GitHubBindingCandidate(repo: repo, trust: trust)
        }
        if let repo = repo(fromReleaseURL: entry.downloadURL) {
            return GitHubBindingCandidate(repo: repo, trust: trust)
        }
        return nil
    }

    static func candidates(bundleIdentifier: String,
                           enabled: [AppEntry],
                           aggregate: [AppEntry])
        -> [GitHubBindingCandidate] {
        let id = BundleID.normalized(bundleIdentifier)
        var seen = Set<String>()
        var result: [GitHubBindingCandidate] = []
        for (entries, trust) in [(enabled, GitHubBindingTrust.enabledSource),
                                 (aggregate, .aggregateSource)] {
            for entry in entries
            where BundleID.normalized(entry.app.bundleIdentifier) == id {
                guard let candidate = candidate(from: entry, trust: trust),
                      seen.insert(candidate.repo.lowercased()).inserted
                else { continue }
                result.append(candidate)
            }
        }
        return result
    }

    static func boundRepo(bundleIdentifier: String)
        -> GitHubBindingCandidate? {
        let all = AppDefaults.store.dictionary(forKey: key)
            as? [String: [String: String]] ?? [:]
        guard let entry = all[BundleID.normalized(bundleIdentifier)],
              let repo = entry["repo"] else { return nil }
        return GitHubBindingCandidate(
            repo: repo,
            trust: GitHubBindingTrust(rawValue: entry["trust"] ?? "")
                ?? .manual)
    }

    static func bind(bundleIdentifier: String,
                     candidate: GitHubBindingCandidate) {
        var all = AppDefaults.store.dictionary(forKey: key)
            as? [String: [String: String]] ?? [:]
        all[BundleID.normalized(bundleIdentifier)] = [
            "repo": candidate.repo, "trust": candidate.trust.rawValue,
        ]
        AppDefaults.store.set(all, forKey: key)
        DiagnosticsLog.record(
            "github binding \(bundleIdentifier) -> \(candidate.repo) (\(candidate.trust.rawValue))")
    }

    static func unbind(bundleIdentifier: String) {
        var all = AppDefaults.store.dictionary(forKey: key)
            as? [String: [String: String]] ?? [:]
        all.removeValue(forKey: BundleID.normalized(bundleIdentifier))
        AppDefaults.store.set(all, forKey: key)
    }

    /// Tags like `nightly`/`latest` sort after digits, and a
    /// hash-only installed version compares as text too; only
    /// compare when both sides look like version numbers.
    static func looksNumeric(_ version: String) -> Bool {
        VersionComparator.comparable(version)
            .range(of: "^[vV]?[0-9]",
                   options: .regularExpression) != nil
    }

    static func hasNewerRelease(tag: String,
                                installedVersion: String) -> Bool {
        guard looksNumeric(tag), looksNumeric(installedVersion)
        else { return false }
        return VersionComparator.isNewer(
            VersionComparator.comparable(tag),
            than: VersionComparator.comparable(installedVersion))
    }

    struct LatestRelease: Sendable {
        var tag: String
        var url: URL?
    }

    /// Latest release of a bound repo (one API call, on demand
    /// from the detail page only; rate limits are logged with
    /// their reset time).
    static func latestRelease(repo: String) async -> LatestRelease? {
        guard let url = URL(
            string: "https://api.github.com/repos/\(repo)/releases/latest")
        else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json",
                         forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared
                .data(for: request),
              let http = response as? HTTPURLResponse else {
            DiagnosticsLog.record("github release fetch failed \(repo)")
            return nil
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            let reset = DiagnosticsLog.rateLimitResetText(
                headers: http.allHeaderFields) ?? "unknown"
            DiagnosticsLog.record(
                "github rate limited \(repo) reset \(reset)")
            return nil
        }
        guard http.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let tag = object["tag_name"] as? String else {
            DiagnosticsLog.record(
                "github release HTTP \(http.statusCode) \(repo)")
            return nil
        }
        return LatestRelease(
            tag: tag,
            url: (object["html_url"] as? String).flatMap(URL.init(string:)))
    }
}
