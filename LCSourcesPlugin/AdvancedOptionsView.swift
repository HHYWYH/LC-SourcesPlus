import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AdvancedOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var silentInstall =
        AppDefaults.store.bool(forKey: "SilentInstallEnabled")
    @State private var confirmingEnable = false
    @ObservedObject private var pluginStore = PluginCatalogStore.shared
    @ObservedObject private var state = AppState.shared
    @State private var confirmingPluginImport = false
    @State private var hiddenExpanded = false
    @State private var aggregateDetection =
        AppDefaults.store.bool(
            forKey: AppState.aggregateDetectionKey)

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(L10n.t("静默安装（实验）", "Silent Install (Experimental)"), isOn: Binding(
                        get: { silentInstall },
                        set: { enabled in
                            if enabled {
                                confirmingEnable = true
                            } else {
                                silentInstall = false
                                AppDefaults.store.set(false, forKey: "SilentInstallEnabled")
                            }
                        }))
                    Text(L10n.t("覆盖更新时自动选择「替换现有应用」，装完自动跳回源+。仅对版本高于已装的更新生效；同 ID 多副本、隐藏应用验证、错误提示仍照常出现。",
                                "Automatically chooses Replace for updates and returns to Sources+ when done. Only for updates newer than the installed version; multiple copies, hidden-app authentication and errors still prompt."))
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle(L10n.t("一键导入插件（实验）",
                                  "One-tap Plugin Import (Experimental)"),
                           isOn: Binding(
                        get: { pluginStore.oneTapImportEnabled },
                        set: { enabled in
                            if enabled {
                                confirmingPluginImport = true
                            } else {
                                pluginStore.setOneTapImportEnabled(false)
                            }
                        }))
                    Text(L10n.t("开启后，插件详情页可一键下载、签名并导入目录所列版本的插件。关闭时只做更新提醒，并跳转上游 Release 手动下载。",
                                "When on, plugin detail pages can download, sign and import the catalog-listed plugin version in one tap. When off, you only get update reminders and a link to download manually from the upstream Release."))
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle(L10n.t("聚合源更新检测",
                                  "Aggregate Update Detection"),
                           isOn: Binding(
                        get: { aggregateDetection },
                        set: { enabled in
                            aggregateDetection = enabled
                            AppDefaults.store.set(
                                enabled,
                                forKey: AppState.aggregateDetectionKey)
                            Task { await AppState.shared.load() }
                        }))
                    Text(L10n.t("用内置源检测启用源未覆盖的已装 App 更新。仅提示、不计角标、不静默安装，可手动安装（同 Bundle ID 可能是他人修改版）。",
                                "Checks built-in sources for updates to installed apps your enabled sources do not cover. Hint only: not counted in the badge and never silently installed; manual install stays available (the same Bundle ID may be someone else's modified build)."))
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    Text(L10n.t("安装", "Install"))
                }
                if !state.hiddenBundleIDs.isEmpty {
                    // Header mirrors history installs: title (count)
                    // with chevron on the left, restore-all on the
                    // right; rows stay plain name + id, no cards.
                    // Collapsed by default, count only.
                    Section {
                        if hiddenExpanded {
                            ForEach(state.hiddenBundleIDs.sorted(),
                                    id: \.self) { id in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(state.hiddenAppNames[id] ?? id)
                                        Text(id).font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(L10n.t("恢复", "Restore")) {
                                        state.unhideApp(id)
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Button {
                                withAnimation {
                                    hiddenExpanded.toggle()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(L10n.t(
                                        "已隐藏软件（\(state.hiddenBundleIDs.count)）",
                                        "Hidden Apps (\(state.hiddenBundleIDs.count))"))
                                    Image(systemName: hiddenExpanded
                                          ? "chevron.down"
                                          : "chevron.right")
                                        .font(.caption2)
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Button(L10n.t("一键恢复全部",
                                          "Restore All")) {
                                for id in state.hiddenBundleIDs.sorted() {
                                    state.unhideApp(id)
                                }
                            }
                            .font(.footnote)
                        }
                    }
                }
            }
            .navigationTitle(L10n.t("高级选项", "Advanced"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成", "Done")) { dismiss() }
                }
            }
            .alert(L10n.t("开启静默安装（实验）？", "Enable Silent Install (Experimental)?"),
                   isPresented: $confirmingEnable) {
                Button(L10n.t("取消", "Cancel"), role: .cancel) {}
                Button(L10n.t("我了解风险，开启", "I Understand, Enable"),
                       role: .destructive) {
                    silentInstall = true
                    AppDefaults.store.set(true, forKey: "SilentInstallEnabled")
                }
            } message: {
                Text(L10n.t("更新将不再弹出替换确认。LiveContainer 会先删除旧版本再移入新包签名，签名失败时旧版本已经丢失且无法回滚。源被投毒或新版本有问题时也会无提示覆盖。来源未知的已装应用也会直接覆盖；换源时需在按钮上再点一次确认。仅建议配合可信源使用。",
                            "Updates will no longer ask before replacing. LiveContainer deletes the old version before moving and signing the new package, so a signing failure loses the working version with no rollback. A compromised source or broken update will also overwrite silently. Apps whose origin is unknown are overwritten directly; switching sources asks for a second tap on the button. Use only with trusted sources."))
            }
            .alert(L10n.t("开启一键导入插件（实验）？",
                          "Enable One-tap Plugin Import (Experimental)?"),
                   isPresented: $confirmingPluginImport) {
                Button(L10n.t("不同意", "I Disagree"), role: .cancel) {}
                Button(L10n.t("我了解风险并自行承担，开启",
                              "I Understand and Accept the Risk"),
                       role: .destructive) {
                    pluginStore.setOneTapImportEnabled(true)
                }
            } message: {
                Text(L10n.t("插件是 dylib 代码，会在 LiveContainer 宿主进程内以宿主权限运行，可访问宿主与 guest 的数据。一键导入会替你从作者上游下载、签名并放入 UIAddOns。目录记录仅为来源与资产核对，不构成安全保证，也不代表逐版真机测试；插件有问题可能导致 LiveContainer 打不开，需用文件 App 删除 LiveContainer/Tweaks/UIAddOns/ 下对应插件文件（及 Tweaks/global/ 镜像）自救。开启即表示你理解上述风险并自行承担后果。不同意请勿开启，关闭时仍可查看更新提醒并手动下载。",
                            "A plugin is dylib code running inside the LiveContainer host process with host privileges, able to access host and guest data. One-tap import downloads it from the author's upstream, signs it and places it in UIAddOns for you. Catalog records cover source and asset checks only; they are not a safety guarantee and do not mean each version was device-tested. A broken plugin can stop LiveContainer from opening; rescue is deleting the plugin file under LiveContainer/Tweaks/UIAddOns/ (and any Tweaks/global/ mirror) in the Files app. Enabling means you understand these risks and accept them yourself. If you disagree, leave it off; update reminders and manual download still work."))
            }
        }
    }
}

struct InstalledDiagnosticsView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var diagnosticsCleared = false

    var body: some View {
        NavigationStack {
            List {
                Section(header: Text(L10n.t("识别概况", "Detection Summary"))) {
                    LabeledContent {
                        Text(state.installedFromOfficialAPI
                             ? L10n.t("官方 API", "Official API")
                             : L10n.t("文件扫描", "File Scan"))
                    } label: { Text(L10n.t("已安装数据来源", "Installed Data Source")) }
                    LabeledContent { Text(L10n.t("\(state.scannedInstalledCount) 个", "\(state.scannedInstalledCount)")) } label: { Text(L10n.t("本次扫描识别", "Found in This Scan")) }
                    LabeledContent { Text(L10n.t("\(state.installedApps.count) 个", "\(state.installedApps.count)")) } label: { Text(L10n.t("已安装合计", "Total Installed")) }
                    Text(L10n.t("若有 App 未被识别为已安装，请把下方列表与缺失的 App 名称反馈给作者。", "If an app isn't detected as installed, please report the list below and the missing app's name to the author."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section(header: Text(L10n.t("路径诊断", "Path Diagnostics"))) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("App Group 路径", "App Group Path")).font(.headline)
                        Text(state.appGroupPath ?? L10n.t("未解析到（LCSharedUtils 不可用）", "Not resolved (LCSharedUtils unavailable)"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    ForEach(state.scanLocations, id: \.path) { location in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(location.exists
                                 ? L10n.t("扫描到 \(location.count) 个", "Found \(location.count)")
                                 : L10n.t("目录不存在", "Folder doesn't exist"))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text(location.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                Section(header: Text(L10n.t("诊断日志", "Diagnostics Log"))) {
                    let lines = diagnosticsCleared
                        ? [] : DiagnosticsLog.lines
                    if lines.isEmpty {
                        Text(L10n.t("暂无记录", "No records yet"))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(lines.suffix(50).enumerated()),
                            id: \.offset) { _, line in
                        Text(line)
                            .font(.caption2)
                            .textSelection(.enabled)
                    }
                    if !lines.isEmpty {
                        Button(L10n.t("清除诊断日志", "Clear Diagnostics Log"),
                               role: .destructive) {
                            DiagnosticsLog.clear()
                            diagnosticsCleared = true
                        }
                    }
                }
                Section(header: Text(L10n.t("已识别的已安装 App", "Detected Installed Apps"))) {
                    if state.installedApps.isEmpty {
                        Text(L10n.t("未识别到任何已安装 App", "No installed apps detected"))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(state.installedApps, id: \.bundlePath) { app in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).font(.headline)
                            Text(versionLine(app))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(app.bundleIdentifier)
                                .font(.caption)
                                .textSelection(.enabled)
                            let aliases = app.allBundleIdentifiers
                                .filter { BundleID.normalized($0)
                                    != BundleID.normalized(app.bundleIdentifier) }
                            if !aliases.isEmpty {
                                Text(L10n.t("别名：\(aliases.joined(separator: ", "))", "Aliases: \(aliases.joined(separator: ", "))"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Text(app.bundlePath)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle(L10n.t("已安装识别诊断", "Installed Detection Diagnostics"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成", "Done")) { dismiss() }
                }
            }
        }
    }

    private func versionLine(_ app: InstalledApp) -> String {
        var parts: [String] = []
        if let version = app.version { parts.append(L10n.t("版本 \(version)", "Version \(version)")) }
        if let build = app.buildVersion { parts.append(L10n.t("构建 \(build)", "Build \(build)")) }
        return parts.isEmpty ? L10n.t("版本未知", "Unknown version") : parts.joined(separator: " · ")
    }
}


/// Self-managed source list: add by URL, swipe to delete.
