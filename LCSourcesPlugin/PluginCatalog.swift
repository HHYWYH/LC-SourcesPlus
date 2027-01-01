import SwiftUI
import UIKit

/// Plugin catalog (LC-Dylib-Catalog) browsing: list + detail only.
/// One-tap import / uninstall / badge land in a later build; no
/// placeholder buttons here.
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
    let approvedPublishedAt: String?
    let approvedUUIDs: [String]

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
}

enum PluginInstallState: Equatable {
    case notInstalled
    case installedApproved(version: String)
    case installedUnknownVersion

    var label: String {
        switch self {
        case .notInstalled:
            return L10n.t("未安装", "Not installed")
        case .installedApproved(let version):
            return L10n.t("已安装 v\(version)", "Installed v\(version)")
        case .installedUnknownVersion:
            return L10n.t("本地安装 · 版本未知", "Local install · unknown version")
        }
    }
}

@MainActor
final class PluginCatalogStore: ObservableObject {
    static let catalogURL = URL(
        string: "https://raw.githubusercontent.com/HHYWYH/LC-Dylib-Catalog/main/catalog.json")!
    private static let cacheKey = "PluginCatalogCacheJSON"

    @Published private(set) var plugins: [CatalogPlugin] = []
    @Published private(set) var installStates: [String: PluginInstallState] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var usingCache = false

    private var hasLoaded = false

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

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            var request = URLRequest(url: Self.catalogURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let parsed = Self.parse(data) else {
                loadFailed = plugins.isEmpty
                return
            }
            plugins = parsed
            usingCache = false
            loadFailed = false
            AppDefaults.store.set(data, forKey: Self.cacheKey)
            refreshInstallStates()
        } catch {
            loadFailed = plugins.isEmpty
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
                approvedPublishedAt: approved["publishedAt"] as? String,
                approvedUUIDs: uuids.map { $0.uppercased() })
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
        if let addOns,
           let files = try? FileManager.default.contentsOfDirectory(
               at: addOns, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "dylib" {
                uuidsByFileName[file.lastPathComponent] =
                    MachOUUIDs.read(at: file)
            }
        }
        var states: [String: PluginInstallState] = [:]
        for plugin in plugins {
            guard let fileUUIDs = uuidsByFileName[plugin.installName] else {
                states[plugin.id] = .notInstalled
                continue
            }
            let approved = Set(plugin.approvedUUIDs)
            states[plugin.id] = fileUUIDs.isDisjoint(with: approved)
                ? .installedUnknownVersion
                : .installedApproved(version: plugin.approvedVersion)
        }
        installStates = states
    }

    func name(forPluginID id: String) -> String {
        plugins.first { $0.id == id }?.name ?? id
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

struct PluginCatalogView: View {
    @ObservedObject var store: PluginCatalogStore
    let searchText: String
    let onOpen: (CatalogPlugin) -> Void

    private var visible: [CatalogPlugin] {
        let query = searchText.lowercased()
        guard !query.isEmpty else { return store.plugins }
        return store.plugins.filter { plugin in
            (plugin.name + " " + plugin.author + " "
                + (plugin.localizedDescription ?? ""))
                .lowercased().contains(query)
        }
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
                        Task { await store.refresh() }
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
                                    ?? .notInstalled) {
                                onOpen(plugin)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .refreshable { await store.refresh() }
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

struct PluginCard: View {
    let plugin: CatalogPlugin
    let state: PluginInstallState
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "puzzlepiece.extension")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1))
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
                Text("v\(plugin.approvedVersion)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.12),
                                in: Capsule())
            }
            if let description = plugin.localizedDescription {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                Text(state.label)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(state == .notInstalled
                        ? Color(red: 0.145, green: 0.569, blue: 1)
                        : Color.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.12),
                                in: Capsule())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.04),
                        radius: 8, x: 0, y: 2))
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture { onOpen() }
    }
}

struct PluginDetailView: View {
    @ObservedObject var store: PluginCatalogStore
    let plugin: CatalogPlugin
    @Environment(\.openURL) private var openURL

    private var state: PluginInstallState {
        store.installStates[plugin.id] ?? .notInstalled
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Color.secondary.opacity(0.15)
                        Image(systemName: "puzzlepiece.extension")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(plugin.name).font(.headline)
                            if plugin.selfMade {
                                Text(L10n.t("作者自制", "By the author"))
                                    .font(.caption2)
                                    .fontWeight(.bold)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(red: 0.145,
                                                      green: 0.569, blue: 1),
                                                in: Capsule())
                            }
                        }
                        Text(plugin.author)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text("v\(plugin.approvedVersion)")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12),
                                    in: Capsule())
                }

                if let description = plugin.localizedDescription {
                    Text(description)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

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

                VStack(alignment: .leading, spacing: 10) {
                    row(L10n.t("已装状态", "Installed"),
                        state.label)
                    row(L10n.t("批准版本", "Approved version"),
                        "v\(plugin.approvedVersion)")
                    if let published = plugin.approvedPublishedAt {
                        row(L10n.t("发布时间", "Published"),
                            String(published.prefix(10)))
                    }
                    row(L10n.t("安装位置", "Placement"),
                        plugin.placementLabel)
                    row(L10n.t("生效方式", "Activation"),
                        plugin.activationText)
                    row(L10n.t("许可证", "License"),
                        plugin.license
                            ?? L10n.t("无许可证", "No license"))
                    row(L10n.t("源码", "Source"),
                        plugin.sourceAvailable
                            ? L10n.t("有源码", "Source available")
                            : L10n.t("无源码", "No source"))
                    HStack(alignment: .top) {
                        Text(L10n.t("仓库", "Repository"))
                            .foregroundStyle(.secondary)
                            .frame(width: 96, alignment: .leading)
                        Button(plugin.repo) {
                            if let url = URL(
                                string: "https://github.com/\(plugin.repo)") {
                                openURL(url)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 20)
                        .fill(Color(.secondarySystemGroupedBackground)))

                Text(L10n.t("一键导入即将推出。目录只收录不转存，插件由作者上游发布；审核为来源与资产核对，不代表逐版真机测试。",
                            "One-tap import is coming soon. The catalog only lists plugins; binaries come from the author's upstream releases. Review covers source and asset checks, not per-version device testing."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(plugin.name)
        .navigationBarTitleDisplayMode(.inline)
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

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
    }
}
