import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - History UI

struct HistoryView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var showingImporter = false
    @State private var exportFile: ExportFile?
    @State private var alertMessage: String?
    @State private var toastMessage: String?
    @State private var confirmingDeleteAll = false
    @State private var confirmingRestoreAllBlacklist = false
    @State private var confirmingPurge: HistoryAppRecord?
    @State private var addingSources = false
    @AppStorage("HistoryAppsCollapsed", store: AppDefaults.store)
    private var appsCollapsed = false
    @AppStorage("HistoryBlacklistCollapsed", store: AppDefaults.store)
    private var blacklistCollapsed = false

    private var entryByID: [String: AppEntry] {
        var map: [String: AppEntry] = [:]
        for entry in state.entries {
            let key = BundleID.normalized(entry.app.bundleIdentifier)
            if map[key] == nil { map[key] = entry }
        }
        return map
    }

    private var missingApps: [HistoryAppRecord] {
        let installedIDs = Set(state.installedApps.flatMap {
            $0.allBundleIdentifiers.map(BundleID.normalized)
        })
        return history.apps.filter { !installedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                actionsSection
                sourcesSection
                appsSection
                blacklistSection
            }
            .task {
                // Entering history re-scans installed apps (no throttle)
                // so records missed while on the App tab are backfilled
                // and migrated ID-only blacklist entries get real
                // names/icons. Returning to the Sources tab already
                // does this via handleSceneBecameActive.
                if !state.isLoading {
                    await state.refreshInstalledOnly()
                }
            }
            .listStyle(.insetGrouped)
            .overlay(alignment: .top) {
                if let toastMessage {
                    Text(toastMessage)
                        .foregroundStyle(.gray)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(Color.white, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: toastMessage)
            .navigationTitle(L10n.t("历史记录", "History"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成", "Done")) { dismiss() }
                }
            }
            .sheet(item: $exportFile) { file in
                ActivityShareView(items: [file.url])
            }
            .fileImporter(isPresented: $showingImporter,
                          allowedContentTypes: [.json]) { result in
                handleImport(result)
            }
            .alert(L10n.t("历史记录", "History"), isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button(L10n.t("好", "OK"), role: .cancel) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
            .confirmationDialog(
                L10n.t("删除全部安装记录？", "Delete All Install Records?"),
                isPresented: $confirmingDeleteAll, titleVisibility: .visible
            ) {
                Button(L10n.t("全部删除", "Delete All"), role: .destructive) {
                    history.deleteAllApps()
                }
                Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.t("删除后进入历史黑名单，扫描不会自动加回；可在下方黑名单中取消恢复。",
                            "Deleted records move to the history blacklist and won't be re-added by scanning; restore them from the blacklist below."))
            }
            .confirmationDialog(
                L10n.t("全部取消黑名单？", "Restore All Blacklisted?"),
                isPresented: $confirmingRestoreAllBlacklist,
                titleVisibility: .visible
            ) {
                Button(L10n.t("全部取消黑名单", "Restore All")) {
                    history.restoreAllBlacklistedApps()
                    Task { await state.refreshInstalledOnly() }
                }
                Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.t("黑名单中的记录将全部恢复到历史安装，扫描也会重新记录这些应用。",
                            "All blacklisted records return to install history, and scans will record these apps again."))
            }
            .confirmationDialog(
                L10n.t("彻底删除这条记录？", "Delete This Record for Good?"),
                isPresented: Binding(
                    get: { confirmingPurge != nil },
                    set: { if !$0 { confirmingPurge = nil } }),
                titleVisibility: .visible
            ) {
                Button(L10n.t("彻底删除", "Delete for Good"),
                       role: .destructive) {
                    if let record = confirmingPurge {
                        history.purgeApp(record)
                    }
                    confirmingPurge = nil
                }
                Button(L10n.t("取消", "Cancel"), role: .cancel) {
                    confirmingPurge = nil
                }
            } message: {
                Text(L10n.t("将清除与该应用有关的所有安装记录，回到未收录状态，等同从来没安装过。当前已安装的在卸载前不会重新收录，卸载后再安装会重新记录。重新导入备份也可以恢复。",
                            "All install records for this app will be cleared, returning it to unrecorded, as if it had never been installed. If it is currently installed, it won't be recorded again until after it is uninstalled; reinstalling after that records it anew. Re-importing a backup can also restore it."))
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                exportBackup()
            } label: {
                Label(L10n.t("导出备份（源 + 安装记录）", "Export Backup (Sources + Installs)"),
                      systemImage: "square.and.arrow.up")
            }
            Button {
                showingImporter = true
            } label: {
                Label(L10n.t("导入备份", "Import Backup"),
                      systemImage: "square.and.arrow.down")
            }
            Button {
                addAllSources()
            } label: {
                Label(addingSources
                        ? L10n.t("正在逐个添加源…", "Adding sources one by one…")
                        : L10n.t("一键添加全部历史源（\(history.sources.count)）",
                                 "Add All History Sources (\(history.sources.count))"),
                      systemImage: "link.badge.plus")
            }
            .disabled(history.sources.isEmpty || addingSources)
            Button {
                history.startReinstall(missingApps)
            } label: {
                Label(L10n.t("一键逐个重装未安装（\(missingApps.count)）",
                             "Reinstall Missing One by One (\(missingApps.count))"),
                      systemImage: "arrow.down.app")
                    .foregroundStyle(Color(red: 0.145, green: 0.569, blue: 1))
            }
            .disabled(missingApps.isEmpty || history.isReinstalling)
            if let status = history.reinstallStatus {
                VStack(alignment: .leading, spacing: 8) {
                    Text(status).font(.subheadline)
                    if history.isReinstalling, let progress = history.reinstallProgress {
                        ProgressView(value: min(1, max(0, progress)))
                            .progressViewStyle(.linear)
                            .tint(Color(red: 0.145, green: 0.569, blue: 1))
                    }
                    if history.reinstallAwaitingDecision {
                        HStack {
                            Button(L10n.t("重试/继续等待", "Retry / Keep Waiting")) {
                                history.reinstallDecision(.retry)
                            }
                            Button(L10n.t("跳过", "Skip")) {
                                history.reinstallDecision(.skip)
                            }
                            Button(L10n.t("停止", "Stop"), role: .destructive) {
                                history.reinstallDecision(.stop)
                            }
                        }
                        .buttonStyle(.bordered)
                    } else if history.isReinstalling {
                        Button(L10n.t("停止重装队列", "Stop Reinstall Queue"),
                               role: .destructive) {
                            history.stopReinstall()
                        }
                    }
                }
            }
        } footer: {
            Text(L10n.t("安装记录在扫描确认装上后自动记录，删除应用也不会消失。重装逐个进行：等上一个装好再发下一个。",
                        "Install records are saved once a scan confirms installation and remain after uninstall. Reinstalls run one at a time, waiting for each to finish."))
        }
    }

    private var sourcesSection: some View {
        Section(header: Text(L10n.t("历史源（\(history.sources.count)）",
                                     "History Sources (\(history.sources.count))"))) {
            if history.sources.isEmpty {
                Text(L10n.t("暂无历史源", "No history sources yet"))
                    .foregroundStyle(.secondary)
            }
            ForEach(history.sources) { record in
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.name).font(.headline).lineLimit(1)
                    Text(record.url)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        history.deleteSource(record)
                    } label: {
                        Label(L10n.t("删除", "Delete"), systemImage: "trash")
                    }
                }
            }
        }
    }

    /// Section header that collapses/expands its list, with an
    /// optional trailing action kept outside the toggle button.
    private func collapsibleHeader<Trailing: View>(
        title: String, collapsed: Binding<Bool>,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    collapsed.wrappedValue.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                    Image(systemName: collapsed.wrappedValue
                          ? "chevron.right" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(collapsed.wrappedValue
                ? L10n.t("已收起", "Collapsed")
                : L10n.t("已展开", "Expanded"))
            Spacer()
            trailing()
        }
    }

    private var appsSection: some View {
        Section(header: collapsibleHeader(
            title: L10n.t("历史安装（\(history.apps.count)）",
                          "Install History (\(history.apps.count))"),
            collapsed: $appsCollapsed,
            trailing: {
            if !history.apps.isEmpty {
                Button(L10n.t("全部删除", "Delete All"), role: .destructive) {
                    confirmingDeleteAll = true
                }
                .font(.caption)
            }
            })) {
            if !appsCollapsed {
                if history.apps.isEmpty {
                    Text(L10n.t("暂无安装记录", "No install records yet"))
                        .foregroundStyle(.secondary)
                }
                ForEach(history.apps) { record in
                    appRow(record)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16,
                                                  bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                history.deleteApp(record)
                            } label: {
                                Label(L10n.t("删除", "Delete"),
                                      systemImage: "trash")
                            }
                        }
                }
            }
        }
    }

    private var blacklistSection: some View {
        Section(header: collapsibleHeader(
            title: L10n.t("历史黑名单（\(history.blacklistedApps.count)）",
                          "History Blacklist (\(history.blacklistedApps.count))"),
            collapsed: $blacklistCollapsed,
            trailing: {
            if !history.blacklistedApps.isEmpty {
                Button(L10n.t("全部取消黑名单", "Restore All")) {
                    confirmingRestoreAllBlacklist = true
                }
                .font(.caption)
            }
            }), footer: Text(L10n.t(
            "删除的安装记录会进入黑名单，扫描不会自动加回。左滑取消黑名单即可恢复到历史安装。",
            "Deleted install records land here and scans won't re-add them. Swipe to restore one back to install history."))) {
            if !blacklistCollapsed {
                if history.blacklistedApps.isEmpty {
                    Text(L10n.t("暂无黑名单记录", "No blacklisted records"))
                        .foregroundStyle(.secondary)
                }
                ForEach(history.blacklistedApps) { record in
                    appRow(record, isBlacklisted: true)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16,
                                                  bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing) {
                            Button {
                                confirmingPurge = record
                            } label: {
                                Label(L10n.t("彻底删除", "Delete for Good"),
                                      systemImage: "trash")
                            }
                            .tint(.red)
                            Button {
                                history.restoreApp(record)
                                Task { await state.refreshInstalledOnly() }
                            } label: {
                                Label(L10n.t("取消黑名单", "Restore"),
                                      systemImage: "arrow.uturn.backward")
                            }
                            .tint(Color(red: 0.145, green: 0.569, blue: 1))
                        }
                }
            }
        }
    }

    /// Same card as the 已安装 page when the app is in a current
    /// source; otherwise a plain card built from the record.
    @ViewBuilder
    private func appRow(_ record: HistoryAppRecord,
                        isBlacklisted: Bool = false) -> some View {
        if let entry = entryByID[record.id]
            ?? BundleIDAliases.source(forActual: record.id)
                .flatMap({ entryByID[BundleID.normalized($0)] }) {
            AppCard(entry: entry, showNewBadge: false,
                    downloadPhase: downloads.phase(for: record.id),
                    onOpen: {},
                    onInstall: { reinstall(record, isBlacklisted: isBlacklisted) })
        } else {
            HStack(alignment: .top, spacing: 12) {
                AppIcon(url: URL(string: record.iconURL), size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.name).font(.headline).lineLimit(1)
                    if !record.developerName.isEmpty {
                        Text(record.developerName)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(metaText(record))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if !record.downloadURL.isEmpty {
                    Button {
                        reinstall(record, isBlacklisted: isBlacklisted)
                    } label: {
                        Text(history.isReinstalling
                             && history.currentReinstallID == record.bundleIdentifier
                             ? L10n.t("取消", "Cancel")
                             : L10n.t("重装", "Reinstall"))
                            .font(.subheadline).fontWeight(.semibold)
                            .foregroundStyle(Color(red: 0.145, green: 0.569, blue: 1))
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .background(Color(red: 0.145, green: 0.569, blue: 1).opacity(0.14),
                                        in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(history.isReinstalling
                              && history.currentReinstallID != record.bundleIdentifier)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color(.secondarySystemGroupedBackground)))
        }
    }

    /// Reinstalling a blacklisted app restores its record first, so
    /// the scan that confirms the install can record it again.
    private func reinstall(_ record: HistoryAppRecord,
                           isBlacklisted: Bool) {
        // Tapping the in-progress row cancels its download/queue.
        if history.isReinstalling,
           history.currentReinstallID == record.bundleIdentifier {
            history.stopReinstall()
            return
        }
        if isBlacklisted { history.restoreApp(record) }
        history.startReinstall([record])
    }

    private func metaText(_ record: HistoryAppRecord) -> String {
        var parts: [String] = []
        if !record.version.isEmpty { parts.append("v\(record.version)") }
        if !record.sourceName.isEmpty { parts.append(record.sourceName) }
        parts.append(record.bundleIdentifier)
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private func exportBackup() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sources-plus-backup.json")
        do {
            try history.exportData().write(to: url, options: [.atomic])
            exportFile = ExportFile(url: url)
        } catch {
            alertMessage = L10n.t("导出失败：\(error.localizedDescription)",
                                  "Export failed: \(error.localizedDescription)")
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                _ = try history.importData(Data(contentsOf: url))
                // Importing a backup means restoring: add all history
                // sources right away instead of a second manual tap.
                addingSources = true
                Task { @MainActor in
                    let urls = history.sources.compactMap { URL(string: $0.url) }
                    await state.addSourcesBatch(urls)
                    addingSources = false
                    showToast(L10n.t("✓ 导入成功", "Imported"))
                }
            } catch {
                showToast(L10n.t("导入失败，请重新导入",
                                 "Import failed, please try again"))
            }
        case .failure:
            showToast(L10n.t("导入失败，请重新导入",
                             "Import failed, please try again"))
        }
    }

    private func showToast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastMessage == message { toastMessage = nil }
        }
    }

    private func addAllSources() {
        addingSources = true
        Task { @MainActor in
            let urls = history.sources.compactMap { URL(string: $0.url) }
            await state.addSourcesBatch(urls)
            addingSources = false
            alertMessage = L10n.t("历史源已逐个添加完成。",
                                  "History sources added one by one.")
        }
    }
}

struct ExportFile: Identifiable {
    var url: URL
    var id: String { url.absoluteString }
}

/// Share sheet presented as a SwiftUI sheet like the other sheets.
struct ActivityShareView: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items,
                                 applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController,
                                context: Context) {}
}
