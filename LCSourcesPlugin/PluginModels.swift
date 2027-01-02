import Foundation

/// Plugin catalog (LC-Dylib-Catalog): browse, detail, one-tap
/// import / uninstall (PluginImport.swift), update badge count.
struct CatalogPlugin: Identifiable, Equatable {
    let id: String
    let nameZh: String?
    let nameEn: String?

    /// Localized display name; catalog name may be a plain
    /// string (old) or {zh, en} (current).
    var name: String {
        L10n.t(nameZh ?? nameEn ?? id, nameEn ?? nameZh ?? id)
    }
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
    static let embeddedVersion = "LCPluginVersion=2.1.1"
    static let embeddedBuild = "LCPluginBuild=15"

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
    /// Parked outside UIAddOns (PluginDisabled/*.off); label
    /// carries the version text when known.
    case disabled(label: String)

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
        case .disabled(let version):
            return version.isEmpty
                ? L10n.t("已停用", "Disabled")
                : L10n.t("已停用 v\(version)", "Disabled v\(version)")
        }
    }
}
