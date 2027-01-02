import Foundation

/// Version comparison rules:
/// - strip a leading "v"/"V" (when followed by a digit)
/// - split on ".", "-" and "_"
/// - numeric segments compare numerically, others lexicographically
/// - missing trailing segments count as 0, so 1.0 == 1.0.0 < 1.0.1
enum VersionComparator {
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = split(segments(of: lhs))
        let right = split(segments(of: rhs))
        let core = compareList(left.core, right.core)
        if core != .orderedSame { return core }
        // Same core: "1.0-beta" < "1.0".
        switch (left.pre.isEmpty, right.pre.isEmpty) {
        case (true, true): return .orderedSame
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        case (false, false): return compareList(left.pre, right.pre)
        }
    }

    private static let preReleaseRank = [
        "dev": "0", "alpha": "1", "beta": "2", "pre": "3", "preview": "3", "rc": "4",
    ]

    /// Splits at the first pre-release marker; "beta10" becomes rank 2, then 10.
    private static func split(_ segments: [String]) -> (core: [String], pre: [String]) {
        for (index, segment) in segments.enumerated() {
            let word = String(segment.prefix(while: \.isLetter)).lowercased()
            let number = String(segment.dropFirst(word.count))
            guard let rank = preReleaseRank[word],
                  number.allSatisfy(\.isNumber) else { continue }
            let pre = [rank] + (number.isEmpty ? [] : [number])
                + segments[(index + 1)...]
            return (Array(segments[..<index]), pre)
        }
        return (segments, [])
    }

    private static func compareList(_ a: [String], _ b: [String]) -> ComparisonResult {
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : "0"
            let right = index < b.count ? b[index] : "0"
            let result = compareSegment(left, right)
            if result != .orderedSame { return result }
        }
        return .orderedSame
    }

    static func compareBuild(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
        compareSegment(lhs ?? "0", rhs ?? "0")
    }

    static func compareVersions(_ lhs: AppVersion, _ rhs: AppVersion) -> ComparisonResult {
        let byVersion = compare(lhs.version, rhs.version)
        if byVersion != .orderedSame { return byVersion }
        return compareBuild(lhs.buildVersion, rhs.buildVersion)
    }

    /// Version with git-hash segments removed, for UPDATE
    /// JUDGEMENT only (sorting keeps the raw string): a hash
    /// segment compares lexicographically and invents updates
    /// ("1.0-a1b2c3d" vs "1.0-9f8e7d6"). Segments that are pure
    /// numbers or words (beta/rc) are kept, so beta users still
    /// get beta updates; no blanket beta suppression.
    static func comparable(_ version: String) -> String {
        let parts = version.split(
            whereSeparator: { ".-_+ ".contains($0) }).map(String.init)
        let kept = parts.filter { part in
            let isHash = (7...40).contains(part.count)
                && part.allSatisfy { $0.isHexDigit }
                && part.contains(where: { $0.isLetter })
                && part.contains(where: { $0.isNumber })
            return !isHash
        }
        return kept.count == parts.count
            ? version : kept.joined(separator: ".")
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(current, candidate) == .orderedAscending
    }

    private static func segments(of version: String) -> [String] {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if (text.hasPrefix("v") || text.hasPrefix("V")),
           text.dropFirst().first?.isNumber == true {
            text = String(text.dropFirst())
        }
        return text.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" })
            .map(String.init)
    }

    private static func compareSegment(_ lhs: String, _ rhs: String) -> ComparisonResult {
        if let left = Int(lhs), let right = Int(rhs) {
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
            return .orderedSame
        }
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }
}
