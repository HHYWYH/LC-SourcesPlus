import SwiftUI
import UIKit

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
                                let state = store.installStates[plugin.id]
                                    ?? .notInstalled
                                if state != .notInstalled,
                                   plugin.id != "sources-plus" {
                                    Button {
                                        let enabling =
                                            store.isDisabled(state)
                                        if store.setEnabled(
                                            enabling, for: plugin) {
                                            showingRestartHint = true
                                        } else {
                                            let conflicts = enabling
                                                ? store.installedConflicts(
                                                    of: plugin) : []
                                            alertMessage =
                                                conflicts.isEmpty
                                                ? L10n.t(
                                                    "操作失败，文件未移动。",
                                                    "Failed; no file was moved.")
                                                : L10n.t(
                                                    "与已启用的 \(conflicts.joined(separator: "、")) 冲突，不能同时启用。请先停用或卸载对方。",
                                                    "Conflicts with enabled \(conflicts.joined(separator: ", ")); they cannot be enabled together. Disable or uninstall the other plugin first.")
                                        }
                                    } label: {
                                        Label(store.isDisabled(state)
                                              ? L10n.t("启用（重启后生效）",
                                                       "Enable (restart to apply)")
                                              : L10n.t("停用（重启后生效）",
                                                       "Disable (restart to apply)"),
                                              systemImage: store.isDisabled(state)
                                                  ? "play.circle"
                                                  : "pause.circle")
                                    }
                                }
                                if store.hasBackup(plugin) {
                                    Button {
                                        if store.restoreBackup(plugin) {
                                            showingRestartHint = true
                                        } else {
                                            let conflicts =
                                                state == .notInstalled
                                                ? store.installedConflicts(
                                                    of: plugin) : []
                                            alertMessage =
                                                conflicts.isEmpty
                                                ? L10n.t(
                                                    "回退失败，当前文件未被替换。",
                                                    "Restore failed; the current file was not replaced.")
                                                : L10n.t(
                                                    "与已启用的 \(conflicts.joined(separator: "、")) 冲突，不能回退启用。请先停用或卸载对方。",
                                                    "Conflicts with enabled \(conflicts.joined(separator: ", ")); cannot restore into the load directory. Disable or uninstall the other plugin first.")
                                        }
                                    } label: {
                                        Label(L10n.t("回退上一版（重启后生效）",
                                                     "Restore Previous (restart to apply)"),
                                              systemImage: "arrow.uturn.backward")
                                    }
                                }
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
        .alert(L10n.t("重启后生效", "Restart to Apply"),
               isPresented: $showingRestartHint) {
            Button(L10n.t("立即退出", "Exit Now")) {
                store.exitNow()
            }
            Button(L10n.t("稍后", "Later"), role: .cancel) {}
        } message: {
            Text(L10n.t("退出后重新打开 LiveContainer 生效。",
                        "Exit and reopen LiveContainer to apply."))
        }
        .alert(L10n.t("操作失败", "Failed"),
               isPresented: Binding(
                   get: { alertMessage != nil },
                   set: { if !$0 { alertMessage = nil } })) {
            Button(L10n.t("好", "OK"), role: .cancel) {
                alertMessage = nil
            }
        } message: {
            Text(alertMessage ?? "")
        }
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
