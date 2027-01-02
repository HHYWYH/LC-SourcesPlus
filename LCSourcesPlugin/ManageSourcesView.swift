import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ManageSourcesView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var pluginStore = PluginCatalogStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var newURL = ""
    @State private var errorMessage: String?
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField(L10n.t("源 URL", "Source URL"), text: $newURL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                        Button(L10n.t("添加", "Add")) { add() }
                            .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                    Button(L10n.t("从 LC 原生源导入", "Import from LiveContainer Sources")) {
                        Task {
                            let added = await state.importNativeSources()
                            importMessage = added > 0
                                ? L10n.t("已导入 \(added) 个源", "Imported \(added) source(s)")
                                : L10n.t("没有新的源，已经是最新", "No new sources; already up to date")
                        }
                    }
                    Button(L10n.t("恢复默认源", "Restore Default Sources")) {
                        Task {
                            let added = await state.restoreDefaultSources()
                            importMessage = added > 0
                                ? L10n.t("已恢复 \(added) 个默认源", "Restored \(added) default source(s)")
                                : L10n.t("默认源都在，无需恢复", "All default sources present")
                        }
                    }
                    if let importMessage {
                        Text(importMessage).foregroundStyle(.secondary).font(.footnote)
                    }
                }
                Section(L10n.t("我的源", "My Sources")) {
                    ForEach(state.managedSourceURLs, id: \.absoluteString) { url in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sourceName(for: url)).font(.body)
                                Text(url.absoluteString)
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { !state.disabledSourceURLs.contains(url.absoluteString) },
                                set: { enabled in
                                    Task { await state.setSourceEnabled(url, enabled: enabled) }
                                }))
                                .labelsHidden()
                        }
                    }
                    .onDelete { offsets in
                        let urls = state.managedSourceURLs
                        for index in offsets {
                            Task { await state.removeManagedSource(urls[index]) }
                        }
                    }
                }
                // Plugin sources are separate from IPA sources:
                // a catalog decides which host plugins are
                // offered, so custom plugin sources are not
                // open yet — only the built-in catalog, which
                // can be disabled (hides the Plugins category).
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("插件目录（内置）",
                                        "Plugin Catalog (Built-in)"))
                                .font(.body)
                            Text(PluginCatalogStore.catalogURL
                                .absoluteString)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { pluginStore.pluginSourceEnabled },
                            set: { pluginStore
                                .setPluginSourceEnabled($0) }))
                            .labelsHidden()
                    }
                } header: {
                    Text(L10n.t("插件源", "Plugin Sources"))
                } footer: {
                    Text(L10n.t("停用后「插件」分类隐藏，角标不再计插件更新。暂不支持添加自定义插件源。",
                                "Disabling hides the Plugins category and stops counting plugin updates in the badge. Custom plugin sources are not supported yet."))
                }
            }
            .navigationTitle(L10n.t("管理源", "Manage Sources"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成", "Done")) { dismiss() }
                }
            }
        }
    }

    private func sourceName(for url: URL) -> String {
        if let name = state.sourceNameByURL[
            SourceURLNormalizer.normalized(url)], !name.isEmpty {
            return name
        }
        if let name = HistoryStore.shared.sourceName(for: url),
           !name.isEmpty {
            return name
        }
        if let preset = LiveContainerDiscovery
            .defaultSourceNames[url.absoluteString] {
            return preset
        }
        return url.host ?? url.absoluteString
    }

    private func add() {
        let text = newURL.trimmingCharacters(in: .whitespaces)
        guard let url = LiveContainerDiscovery.parseSourceURLString(text),
              url.scheme == "http" || url.scheme == "https" else {
            errorMessage = L10n.t("URL 格式不对", "Invalid URL")
            return
        }
        if SourceURLNormalizer.contains(state.managedSourceURLs, url) {
            errorMessage = L10n.t("这个源已经添加过了", "This source is already added")
            return
        }
        errorMessage = nil
        newURL = ""
        Task { await state.addManualSource(url) }
    }
}


