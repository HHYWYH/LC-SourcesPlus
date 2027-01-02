import SwiftUI
import UIKit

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
            let reset = DiagnosticsLog.rateLimitResetText(
                headers: http.allHeaderFields) ?? "unknown"
            DiagnosticsLog.record(
                "github stars rate limited reset \(reset)")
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

