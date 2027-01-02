import SwiftUI
import UIKit

struct PluginDetailView: View {
    @ObservedObject var store: PluginCatalogStore
    @ObservedObject private var repoStars = RepoStars.shared
    let plugin: CatalogPlugin
    var showStars = false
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
    @State private var showingToggle = false
    @State private var showingRestore = false
    @State private var showingRestartHint = false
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
                        if !(plugin.placement == "uiaddons"
                             && plugin.status == "active") {
                            infoRow(L10n.t("生效方式", "Activation"),
                                    plugin.activationText)
                        }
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
            Text(L10n.t("本地已有同名插件（可能是手动拷入的，版本与目录记录不同或未知）。导入 v\(plugin.approvedVersion) 会先把旧文件备份到 LiveContainer/PluginBackups/ 再覆盖。",
                        "A same-name plugin is already installed (possibly copied manually; its version differs from the catalog record or is unknown). Importing v\(plugin.approvedVersion) backs the old file up to LiveContainer/PluginBackups/ first."))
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
                            .map { "LiveContainer/\($0)" }
                            .joined(separator: "\n"),
                    "\n\nAfter uninstalling you will be asked whether to clean up its data folders:\n"
                        + plugin.dataPaths
                            .map { "LiveContainer/\($0)" }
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
                            .map { "LiveContainer/\($0)" }
                            .joined(separator: "\n")
                        + "\n\n清理将在下次启动时删除这些文件夹，插件的配置、日志和下载内容（如三合一的 downloads）会永久删除、不可恢复，重装后需重新配置。保留则重装可恢复原配置，但会残留占用空间。",
                        "The plugin file is deleted. Its data folders remain:\n"
                        + plugin.dataPaths
                            .map { "LiveContainer/\($0)" }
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
        .alert(store.isDisabled(state)
               ? L10n.t("启用插件？", "Enable Plugin?")
               : L10n.t("停用插件？", "Disable Plugin?"),
               isPresented: $showingToggle) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(store.isDisabled(state)
                   ? L10n.t("启用", "Enable")
                   : L10n.t("停用", "Disable")) {
                if store.setEnabled(store.isDisabled(state),
                                    for: plugin) {
                    showingRestartHint = true
                } else {
                    let conflicts = store.isDisabled(state)
                        ? store.installedConflicts(of: plugin) : []
                    alertMessage = conflicts.isEmpty
                        ? L10n.t("操作失败，文件未移动。",
                                 "Failed; no file was moved.")
                        : L10n.t(
                            "与已启用的 \(conflicts.joined(separator: "、")) 冲突，不能同时启用。请先停用或卸载对方。",
                            "Conflicts with enabled \(conflicts.joined(separator: ", ")); they cannot be enabled together. Disable or uninstall the other plugin first.")
                }
            }
        } message: {
            Text(store.isDisabled(state)
                ? L10n.t("将把插件文件移回 Tweaks/UIAddOns，彻底重启 LiveContainer 后生效。",
                         "Moves the plugin file back into Tweaks/UIAddOns; takes effect after fully restarting LiveContainer.")
                : L10n.t("将把插件文件移出 Tweaks/UIAddOns（不删除），镜像副本一并移除。正在运行的插件无法热卸载，彻底重启 LiveContainer 后才真正停用。排查插件冲突时可用。",
                         "Moves the plugin file out of Tweaks/UIAddOns without deleting it, and removes mirror copies. A running plugin cannot be hot-unloaded; fully restart LiveContainer for it to stop. Useful when isolating plugin conflicts."))
        }
        .alert(L10n.t("回退到上一版？", "Restore Previous Version?"),
               isPresented: $showingRestore) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("回退", "Restore")) {
                if store.restoreBackup(plugin) {
                    showingRestartHint = true
                } else {
                    let conflicts = state == .notInstalled
                        ? store.installedConflicts(of: plugin) : []
                    alertMessage = conflicts.isEmpty
                        ? L10n.t(
                            "回退失败，当前文件未被替换。",
                            "Restore failed; the current file was not replaced.")
                        : L10n.t(
                            "与已启用的 \(conflicts.joined(separator: "、")) 冲突，不能回退启用。请先停用或卸载对方。",
                            "Conflicts with enabled \(conflicts.joined(separator: ", ")); cannot restore into the load directory. Disable or uninstall the other plugin first.")
                }
            }
        } message: {
            Text(L10n.t("将用 LiveContainer/PluginBackups/ 里的上一版替换当前文件；当前文件会先存入备份，再次回退即可换回。彻底重启 LiveContainer 后生效。",
                        "Replaces the current file with the previous version from LiveContainer/PluginBackups/; the current file is saved into the backup first, so restoring again swaps back. Takes effect after fully restarting LiveContainer."))
        }
        .alert(L10n.t("重启后生效", "Restart to Apply"),
               isPresented: $showingRestartHint) {
            Button(L10n.t("立即退出", "Exit Now")) { store.exitNow() }
            Button(L10n.t("稍后", "Later"), role: .cancel) {}
        } message: {
            Text(L10n.t("退出后重新打开 LiveContainer 生效。",
                        "Exit and reopen LiveContainer to apply."))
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
        if showStars, let count = plugin.stars ?? repoStars.stars[plugin.repo] {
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
                text: L10n.t("只展示：暂不支持一键导入，请到仓库手动安装。\(plugin.activationText)",
                             "Display only: one-tap import is not supported yet; install manually from the repository. \(plugin.activationText)"))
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

    /// Two equal-width rows: primary + uninstall, then
    /// disable/enable + restore (full width when alone).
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
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 26)
                                .padding(.vertical, 10)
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
                if state != .notInstalled || store.hasBackup(plugin) {
                    HStack(spacing: 10) {
                        if state != .notInstalled, !isSelf {
                            secondaryButton(
                                title: store.isDisabled(state)
                                    ? L10n.t("启用", "Enable")
                                    : L10n.t("停用", "Disable"),
                                icon: store.isDisabled(state)
                                    ? "play.circle" : "pause.circle") {
                                showingToggle = true
                            }
                        }
                        if store.hasBackup(plugin) {
                            secondaryButton(
                                title: L10n.t("回退上一版",
                                              "Restore Previous"),
                                icon: "arrow.uturn.backward") {
                                showingRestore = true
                            }
                        }
                    }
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
            case .installedMarked, .installedUnknownVersion,
                 .disabled:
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

    private func secondaryButton(title: String, icon: String,
                                 action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 26)
                .padding(.vertical, 10)
                .background(Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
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
