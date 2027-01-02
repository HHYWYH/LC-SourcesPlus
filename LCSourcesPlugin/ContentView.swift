import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var downloads = DownloadManager.shared
    @Environment(\.openURL) private var openURL
    @State private var showingInstalledDiagnostics = false
    @State private var installFailureEntry: AppEntry?
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var selectedSource: String? // nil = all sources
    @State private var selectedCategory: String? // nil = all categories
    @State private var onlyUpdates = false
    @State private var selectedEntry: AppEntry?
    @State private var selectedLocalApp: InstalledApp?
    @ObservedObject private var pluginStore = PluginCatalogStore.shared
    @ObservedObject private var repoStars = RepoStars.shared
    @State private var selectedPlugin: CatalogPlugin?
    @State private var showingAddSource = false
    @State private var showingAdvanced = false
    @State private var showingHistory = false
    @State private var ignoreAllCount: Int?
    @State private var clearIgnoresCount: Int?
    /// Set while a horizontal category swipe is in progress and
    /// kept briefly after it ends: the finger lifting over a
    /// (possibly newly-switched-in) card must never fire its
    /// install button -- a silent install triggered by swiping
    /// tabs is unacceptable. Card open is suppressed too.
    @State private var suppressCardActionsUntil = Date.distantPast

    /// Sentinel selection for the leading "已安装" chip (not a real category).
    private static let installedCategory = "__installed__"
    private static let favoritesCategory = "__favorites__"
    private static let pluginsCategory = "__plugins__"

    /// Everything the list UI needs, derived in ONE pass over entries.
    /// Previously baseEntries/categoryCounts/installedCount/
    /// favoritesCount/filteredEntries each re-filtered the whole list
    /// (and rebuilt search haystacks) on every body evaluation, which
    /// froze scrolling while sources refreshed.
    private struct Derived {
        var baseCount = 0
        var installedCount = 0
        var favoritesCount = 0
        var categoryCounts: [(name: String, count: Int)] = []
        var filtered: [AppEntry] = []
        var localInstalled: [InstalledApp] = []
    }

    private func derive() -> Derived {
        var derived = Derived()
        var counts: [String: Int] = [:]
        var base: [AppEntry] = []
        base.reserveCapacity(state.entries.count)
        let query = searchText.lowercased()
        var installedIDs: Set<String> = []
        var favoriteIDs: Set<String> = []
        var countedCategory: Set<String> = []
        var baseIDs: Set<String> = []
        for entry in state.entries {
            if onlyUpdates && entry.updateInfo == nil { continue }
            if let selectedSource, entry.sourceName != selectedSource { continue }
            if !query.isEmpty && !entry.searchHaystack.contains(query) { continue }
            base.append(entry)
            let bundleID = BundleID.normalized(entry.app.bundleIdentifier)
            baseIDs.insert(bundleID)
            // Same app in multiple sources counts once.
            if entry.isInstalled,
               installedIDs.insert(bundleID).inserted {
                derived.installedCount += 1
            }
            if entry.isFavorite, favoriteIDs.insert(bundleID).inserted {
                derived.favoritesCount += 1
            }
            if let category = entry.categoryName,
               countedCategory.insert(category + "|" + bundleID).inserted {
                counts[category, default: 0] += 1
            }
        }
        derived.baseCount = baseIDs.count
        derived.categoryCounts = counts
            .map { (name: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.name < $1.name
            }
        // Source count spans all enabled sources, unaffected by
        // search / only-updates / category filtering (a single
        // selected source naturally yields 1).
        var sourceURLsByID: [String: Set<String>] = [:]
        for entry in state.entries {
            if let selectedSource, entry.sourceName != selectedSource { continue }
            sourceURLsByID[BundleID.normalized(entry.app.bundleIdentifier),
                           default: []].insert(entry.sourceURL.absoluteString)
        }
        let sourceCounts = sourceURLsByID.mapValues(\.count)
        let filtered: [AppEntry]
        switch selectedCategory {
        case nil:
            filtered = Self.merged(base, sourceCounts: sourceCounts)
        case Self.installedCategory:
            filtered = Self.merged(base.filter(\.isInstalled),
                                   sourceCounts: sourceCounts)
        case Self.favoritesCategory:
            filtered = Self.merged(base.filter(\.isFavorite),
                                   sourceCounts: sourceCounts)
        default:
            filtered = Self.merged(base.filter { $0.categoryName == selectedCategory },
                                   sourceCounts: sourceCounts)
        }
        derived.filtered = EntrySorting.sorted(filtered, order: state.sortOrder,
                                              stars: repoStars.stars,
                                              sidecar: repoStars.sidecarStars)
        // Installed apps not matched to any source entry (respecting
        // learned aliases) still show in the Installed category,
        // even with no sources at all.
        if !onlyUpdates,
           selectedSource == nil {
            var matched = Set<String>()
            for entry in state.entries {
                if let installed = entry.installed {
                    for id in installed.allBundleIdentifiers {
                        matched.insert(BundleID.normalized(id))
                    }
                }
                if let actual = BundleIDAliases.actual(
                    forSource: entry.app.bundleIdentifier) {
                    matched.insert(BundleID.normalized(actual))
                }
            }
            var seen = Set<String>()
            derived.localInstalled = state.installedApps.filter { app in
                let ids = app.allBundleIdentifiers.map(BundleID.normalized)
                guard !ids.contains(where: matched.contains),
                      seen.insert(ids.first ?? "").inserted else { return false }
                if !query.isEmpty {
                    let haystack = (app.name + " " + app.bundleIdentifier).lowercased()
                    if !haystack.contains(query) { return false }
                }
                return true
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            derived.installedCount += derived.localInstalled.count
        }
        return derived
    }

    /// One card per bundle ID across enabled sources: highest
    /// version wins (build, then update availability, then newest
    /// release break ties); `sourceCount` records how many
    /// distinct sources list it. Detail page can switch source.
    /// Ignore state is already keyed by bundle ID + version, so
    /// it is shared across sources.
    static func merged(_ entries: [AppEntry],
                       sourceCounts: [String: Int]) -> [AppEntry] {
        var groups: [String: [AppEntry]] = [:]
        var order: [String] = []
        for entry in entries {
            let id = BundleID.normalized(entry.app.bundleIdentifier)
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(entry)
        }
        return order.compactMap { id in
            guard let group = groups[id], var best = group.first else {
                return nil
            }
            for entry in group.dropFirst() {
                let order = VersionComparator.compare(
                    VersionComparator.comparable(entry.latestVersion?.version ?? ""),
                    VersionComparator.comparable(best.latestVersion?.version ?? ""))
                if order == .orderedDescending
                    || (order == .orderedSame
                        && VersionComparator.compareBuild(
                            entry.latestVersion?.buildVersion,
                            best.latestVersion?.buildVersion) == .orderedDescending)
                    || (order == .orderedSame
                        && entry.updateInfo != nil && best.updateInfo == nil) {
                    best = entry
                }
            }
            best.sourceCount = sourceCounts[id] ?? Set(group.map(\.sourceURL.absoluteString)).count
            best.isFavorite = group.contains(where: \.isFavorite)
            best.showsNewBadge = group.contains(where: \.showsNewBadge)
            return best
        }
    }

    var body: some View {
        let derived = derive()
        return NavigationStack {
            mainStack(derived)
                .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingInstalledDiagnostics) {
                InstalledDiagnosticsView()
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedEntry != nil },
                set: { if !$0 { selectedEntry = nil } }
            )) {
                if let entry = selectedEntry {
                    AppDetailView(entry: entry)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedLocalApp != nil },
                set: { if !$0 { selectedLocalApp = nil } }
            )) {
                if let app = selectedLocalApp {
                    LocalInstalledDetailView(app: app)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedPlugin != nil },
                set: { if !$0 { selectedPlugin = nil } }
            )) {
                if let plugin = selectedPlugin {
                    PluginDetailView(store: pluginStore, plugin: plugin,
                                     showStars: state.sortOrder == .stars)
                }
            }
            .overlay(alignment: .bottom) {
                if let notice = pluginStore.cleanupNotice {
                    Text(notice)
                        .font(.caption)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .task {
                            try? await Task.sleep(
                                nanoseconds: 4_000_000_000)
                            pluginStore.cleanupNotice = nil
                        }
                }
            }
            .sheet(isPresented: $showingHistory) {
                HistoryView()
                    .environmentObject(state)
            }
            .alert(L10n.t("忽略所有更新", "Ignore All Updates"), isPresented: Binding(
                get: { ignoreAllCount != nil },
                set: { if !$0 { ignoreAllCount = nil } }
            )) {
                Button(L10n.t("忽略", "Ignore")) {
                    state.ignoreAllUpdates()
                    pluginStore.ignoreAllPluginUpdates()
                    ignoreAllCount = nil
                }
                Button(L10n.t("取消", "Cancel"), role: .cancel) {
                    ignoreAllCount = nil
                }
            } message: {
                Text(L10n.t("忽略当前 \(ignoreAllCount ?? 0) 个更新（含插件）？之后发布更新的版本时仍会提示。",
                            "Ignore the current \(ignoreAllCount ?? 0) update(s), plugins included? Newer releases will still prompt."))
            }
            .alert(L10n.t("清除全部忽略", "Clear All Ignored"), isPresented: Binding(
                get: { clearIgnoresCount != nil },
                set: { if !$0 { clearIgnoresCount = nil } }
            )) {
                Button(L10n.t("清除", "Clear"), role: .destructive) {
                    state.clearAllIgnoredUpdates()
                    pluginStore.clearAllIgnoredPluginUpdates()
                    clearIgnoresCount = nil
                }
                Button(L10n.t("取消", "Cancel"), role: .cancel) {
                    clearIgnoresCount = nil
                }
            } message: {
                Text(L10n.t("清除全部 \(clearIgnoresCount ?? 0) 条忽略记录？仍为最新版本的更新会重新提示。",
                            "Clear all \(clearIgnoresCount ?? 0) ignored record(s)? Updates that are still the latest version will prompt again."))
            }
            .sheet(isPresented: $showingAddSource) {
                ManageSourcesView()
                    .environmentObject(state)
            }
            .sheet(isPresented: $showingAdvanced) {
                AdvancedOptionsView()
            }
            .alert(L10n.t("无法调起安装", "Couldn't Start Install"), isPresented: Binding(
                get: { installFailureEntry != nil },
                set: { if !$0 { installFailureEntry = nil } }
            )) {
                Button(L10n.t("复制下载链接", "Copy Download Link")) {
                    if let url = installFailureEntry?.downloadURL {
                        UIPasteboard.general.string = url.absoluteString
                    }
                    installFailureEntry = nil
                }
                Button(L10n.t("好", "OK"), role: .cancel) { installFailureEntry = nil }
            } message: {
                Text(L10n.t("未能调起主 LiveContainer 安装。\n\n\(InstallLauncher.guidanceText)\n\n也可以复制下载链接后手动在主 LiveContainer 中安装。", "Couldn't start installation in the primary LiveContainer.\n\n\(InstallLauncher.guidanceText)\n\nYou can also copy the download link and install manually in the primary LiveContainer."))
            }
        }
    }

    /// Dismiss the keyboard when the search field is empty, so
    /// scrolling the list or leaving the Sources tab does not leave
    /// the keyboard covering the screen. With text entered the
    /// keyboard stays, since the user is mid-search.
    private func dismissKeyboardIfSearchEmpty() {
        guard searchText.isEmpty else { return }
        searchFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil)
    }

    @ViewBuilder
    private func mainStack(_ derived: Derived) -> some View {
        VStack(spacing: 0) {
            dylibHeader
            dylibSearchField
            filterBar
            if state.isRefreshing && !state.entries.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在更新源…", "Updating sources…"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 4)
            }
            // Always visible: with zero sources the Installed tab
            // is the only way to reach local app cards.
            categoryChips(derived)
            if !state.visibleAggregateHints.isEmpty {
                aggregateHints
            }
            content(derived)
                // Horizontal swipe cycles categories (wrapping both
                // ways). Simultaneous so list scrolling and card taps
                // keep working; only a clearly horizontal drag counts.
                // Attached to content (list AND empty states) so an
                // empty category can be swiped out of; the chip strip
                // above keeps its own horizontal scrolling.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if abs(dx) > 24, abs(dx) > abs(dy) * 1.5,
                               suppressCardActionsUntil
                                   < Date().addingTimeInterval(0.5) {
                                suppressCardActionsUntil =
                                    Date().addingTimeInterval(1)
                            }
                        }
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if abs(dx) > 24, abs(dx) > abs(dy) * 1.5 {
                                // Cooldown past touch-up: whichever
                                // card ends up under the finger, its
                                // install button cannot fire.
                                suppressCardActionsUntil =
                                    Date().addingTimeInterval(0.8)
                            }
                            switchCategory(translation: value.translation,
                                           derived: derived)
                        }
                )
        }
        .background(Color(.systemGroupedBackground))
        .onReceive(NotificationCenter.default.publisher(
            for: Notification.Name("SourcesPlusTabWillHide"))) { _ in
            dismissKeyboardIfSearchEmpty()
        }
    }

    /// Aggregate-source hints: hint only, not in badge, never
    /// silently installed; tapping opens detail where manual
    /// install stays available. Collapsed + height-capped so
    /// many hints cannot squeeze the main list.
    private var aggregateHints: some View {
        let hints = state.visibleAggregateHints
        return DisclosureGroup(
            L10n.t("聚合源提示（\(hints.count)，不计角标）",
                   "Aggregate hints (\(hints.count), not in badge)")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(hints) { entry in
                        Button {
                            selectedEntry = entry
                        } label: {
                            HStack {
                                Text(entry.app.name).lineLimit(1)
                                Spacer()
                                if let update = entry.updateInfo {
                                    Text(L10n.t("可更新 \(update.installedVersion) → \(update.latestVersion)",
                                                "Update \(update.installedVersion) → \(update.latestVersion)"))
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 180)
        }
        .font(.caption)
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    /// Menu (+) and refresh actions in the custom header.
    @ViewBuilder
    private var headerActions: some View {
        Menu {
            Button {
                showingAddSource = true
            } label: {
                Label(L10n.t("管理源", "Manage Sources"), systemImage: "list.bullet.rectangle")
            }
            Button {
                showingHistory = true
            } label: {
                Label(L10n.t("历史记录", "History"),
                      systemImage: "clock.arrow.circlepath")
            }
            // Shared with plugins: one ignore-all / clear-all
            // covers IPA and plugin updates together.
            let totalUpdates = state.updateCount
                + pluginStore.pluginUpdateCount
            let totalIgnored = state.ignoredVersions.count
                + pluginStore.ignoredPluginUpdates.count
            if totalUpdates > 0 {
                Button {
                    ignoreAllCount = totalUpdates
                } label: {
                    Label(L10n.t("忽略所有更新（\(totalUpdates)）", "Ignore All Updates (\(totalUpdates))"),
                          systemImage: "bell.slash")
                }
            } else if totalIgnored > 0 {
                Button {
                    clearIgnoresCount = totalIgnored
                } label: {
                    Label(L10n.t("清除全部忽略（\(totalIgnored)）", "Clear All Ignored (\(totalIgnored))"),
                          systemImage: "bell")
                }
            }
            Button {
                showingInstalledDiagnostics = true
            } label: {
                Label(L10n.t("已安装识别诊断", "Installed Detection Diagnostics"), systemImage: "stethoscope")
            }
            Button {
                showingAdvanced = true
            } label: {
                Label(L10n.t("高级选项", "Advanced"), systemImage: "gearshape.2")
            }
            Divider()
            Button {
                if let url = URL(string: "https://github.com/HHYWYH/LC-SourcesPlus") {
                    openURL(url)
                }
            } label: {
                Label(L10n.t("支持作者 · GitHub 点 Star", "Support the Author · Star on GitHub"), systemImage: "star.fill")
            }
            Text("v2.1.1 (9)")
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .center)
        } label: {
            Image(systemName: "plus.circle")
        }
        Button {
            Task {
                async let apps: Void = state.load(forceNetwork: true)
                async let catalog: Void = pluginStore.refresh(force: true)
                _ = await (apps, catalog)
            }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .disabled(state.isLoading)
    }

    private var dylibHeader: some View {
        HStack(alignment: .center) {
            Text(L10n.t("源+", "Sources+"))
                .font(.largeTitle.weight(.bold))
            Spacer()
            HStack(spacing: 20) {
                headerActions
            }
            .font(.title3)
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var dylibSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(text: $searchText, prompt: Text(L10n.t("搜索 App、开发者或 Bundle ID", "Search apps, developers, or Bundle ID"))) { EmptyView() }
                .autocorrectionDisabled()
                .focused($searchFocused)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemFill), in: Capsule())
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
    private var filterBar: some View {
        HStack(spacing: 12) {
            Menu {
                Button(L10n.t("全部源", "Sources")) { selectedSource = nil }
                ForEach(state.sourceNames, id: \.self) { name in
                    Button(name) { selectedSource = name }
                }
            } label: {
                Label(selectedSource ?? L10n.t("全部源", "Sources"), systemImage: "line.3.horizontal.decrease.circle")
                    .lineLimit(1)
            }
            // Single plugin source: source filtering is
            // meaningless on the plugins page. Keep it
            // visible but greyed out and unresponsive.
            .foregroundStyle(selectedCategory == Self.pluginsCategory ? Color.secondary : Color.accentColor)
            .disabled(selectedCategory == Self.pluginsCategory)
            Menu {
                ForEach(EntrySortOrder.allCases, id: \.self) { order in
                    Button {
                        state.setSortOrder(order)
                        if order == .stars {
                            for entry in state.entries where entry.resolvedStars(cached: repoStars.stars, sidecar: repoStars.sidecarStars) == nil {
                                repoStars.request(entry.githubRepo)
                            }
                        }
                    } label: {
                        if state.sortOrder == order {
                            Label(order.title, systemImage: "checkmark")
                        } else {
                            Text(order.title)
                        }
                    }
                }
            } label: {
                Label(state.sortOrder.title, systemImage: "arrow.up.arrow.down")
                    .lineLimit(1)
            }
            Spacer()
            Toggle(isOn: $onlyUpdates) { Text(L10n.t("仅看可更新", "Updates Only")) }
                .toggleStyle(.switch)
                .fixedSize()
        }
        .font(.subheadline)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// Stable ScrollViewReader ids for the category chips.
    private func chipID(for category: String?) -> String {
        switch category {
        case Self.installedCategory: return "chip-installed"
        case Self.favoritesCategory: return "chip-favorites"
        case Self.pluginsCategory: return "chip-plugins"
        case nil: return "chip-all"
        default: return "chip-category-\(category ?? "")"
        }
    }

    /// Swipe left/right to move through [已安装, 插件, 收藏, 全部,
    /// categories…], wrapping around at both ends.
    private func switchCategory(translation: CGSize, derived: Derived) {
        let dx = translation.width, dy = translation.height
        guard abs(dx) > 60, abs(dx) > abs(dy) * 1.5 else { return }
        let tabs: [String?] = [Self.installedCategory]
            + (pluginStore.pluginSourceEnabled
                ? [Self.pluginsCategory] : [])
            + (derived.favoritesCount > 0 ? [Self.favoritesCategory] : []) + [nil]
            + derived.categoryCounts.map { $0.name as String? }
        guard tabs.count > 1 else { return }
        let index = tabs.firstIndex(of: selectedCategory) ?? 2
        let next = (index + (dx < 0 ? 1 : -1) + tabs.count) % tabs.count
        // Instant switch: animating the assignment cross-faded old
        // and new cards (ghosting). Chip-bar scroll still animates
        // via onChange.
        selectedCategory = tabs[next]
    }

    private func categoryChips(_ derived: Derived) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    categoryChip(title: L10n.t("已安装", "Installed"), count: derived.installedCount,
                                 isSelected: selectedCategory == Self.installedCategory,
                                 showsUpdateDot: state.updateCount > 0) {
                        selectedCategory = Self.installedCategory
                    }
                    .id(chipID(for: Self.installedCategory))
                    if pluginStore.pluginSourceEnabled {
                        categoryChip(title: L10n.t("插件", "Plugins"),
                                     count: pluginStore.plugins.count,
                                     isSelected: selectedCategory == Self.pluginsCategory,
                                     showsUpdateDot: pluginStore.pluginUpdateCount > 0,
                                     updateDotColor: .orange) {
                            selectedCategory = Self.pluginsCategory
                        }
                        .id(chipID(for: Self.pluginsCategory))
                    }
                    if derived.favoritesCount > 0 {
                        categoryChip(title: L10n.t("收藏", "Favorites"), count: derived.favoritesCount,
                                     isSelected: selectedCategory == Self.favoritesCategory) {
                            selectedCategory = Self.favoritesCategory
                        }
                        .id(chipID(for: Self.favoritesCategory))
                    }
                    categoryChip(title: L10n.t("全部", "All"), count: derived.baseCount,
                                 isSelected: selectedCategory == nil) {
                        selectedCategory = nil
                    }
                    .id(chipID(for: nil))
                    ForEach(derived.categoryCounts, id: \.name) { item in
                        categoryChip(title: item.name, count: item.count,
                                     isSelected: selectedCategory == item.name) {
                            selectedCategory = item.name
                        }
                        .id(chipID(for: item.name))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .onChange(of: pluginStore.pluginSourceEnabled) { enabled in
                if !enabled && selectedCategory == Self.pluginsCategory {
                    selectedCategory = Self.installedCategory
                }
            }
            .onChange(of: derived.favoritesCount) { count in
                if count == 0 && selectedCategory == Self.favoritesCategory {
                    selectedCategory = nil
                }
            }
            .onChange(of: derived.categoryCounts.map(\.name)) { names in
                if let selected = selectedCategory,
                   selected != Self.installedCategory,
                   selected != Self.favoritesCategory,
                   selected != Self.pluginsCategory,
                   !names.contains(selected) {
                    selectedCategory = nil
                }
            }
            .onChange(of: selectedCategory) { newValue in
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(chipID(for: newValue), anchor: .center)
                }
            }
        }
        .task { await pluginStore.loadIfNeeded() }
    }

    private func categoryChip(title: String, count: Int, isSelected: Bool,
                              showsUpdateDot: Bool = false,
                              updateDotColor: Color = .red,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(title) (\(count))")
                .font(.subheadline)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(isSelected ? Color(red: 0.145, green: 0.569, blue: 1)
                                       : Color.secondary.opacity(0.12),
                            in: Capsule())
                // Plain dot, no number: the merged tab badge
                // already carries the count; this only says which
                // side has updates (red = installed apps,
                // orange = plugins).
                .overlay(alignment: .topTrailing) {
                    if showsUpdateDot {
                        Circle()
                            .fill(updateDotColor)
                            .frame(width: 8, height: 8)
                            .offset(x: 1, y: -1)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func content(_ derived: Derived) -> some View {
        if selectedCategory == Self.pluginsCategory
            && pluginStore.pluginSourceEnabled {
            PluginCatalogView(store: pluginStore, searchText: searchText,
                              sortOrder: state.sortOrder,
                              onlyUpdates: onlyUpdates) {
                guard Date() >= suppressCardActionsUntil else { return }
                selectedPlugin = $0
            }
        } else if state.isLoading && state.entries.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text(L10n.t("正在读取源…", "Loading sources…")).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.sourceURLs.isEmpty && selectedCategory == nil {
            emptyState(
                icon: "tray",
                title: L10n.t("没有找到源", "No Sources Found"),
                message: L10n.t("还没有启用源。在「管理源」里添加源 URL，或启用内置 IPA 源。", "No sources yet. Add a source URL in Manage Sources, or enable a built-in IPA source."))
        } else if derived.filtered.isEmpty && derived.localInstalled.isEmpty && selectedCategory != nil {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } else if derived.filtered.isEmpty && derived.localInstalled.isEmpty {
            emptyState(
                icon: "magnifyingglass",
                title: onlyUpdates ? L10n.t("没有可更新的 App", "No Updates Available") : L10n.t("没有符合条件的 App", "No Matching Apps"),
                message: state.errors.isEmpty
                    ? L10n.t("试试调整搜索或筛选条件。", "Try adjusting your search or filters.")
                    : L10n.t("部分源读取失败：\n", "Some sources failed to load:\n") + state.errors.joined(separator: "\n"))
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(derived.filtered) { entry in
                        AppCard(entry: entry,
                                stars: entry.resolvedStars(
                                        cached: repoStars.stars,
                                        sidecar: repoStars.sidecarStars),
                                showInstalledVersion: selectedCategory == Self.installedCategory,
                                downloadPhase: downloads.phase(
                                    for: entry.app.bundleIdentifier),
                                onOpen: {
                                    guard Date() >= suppressCardActionsUntil
                                    else { return }
                                    selectedEntry = entry
                                },
                                onInstall: { install(entry) })
                            .equatable()
                            .contextMenu {
                                Button {
                                    state.toggleFavorite(entry)
                                } label: {
                                    Label(entry.isFavorite ? L10n.t("取消收藏", "Unfavorite") : L10n.t("收藏", "Favorites"),
                                          systemImage: entry.isFavorite
                                              ? "bookmark.slash" : "bookmark")
                                }
                                if !entry.isInstalled {
                                    Button(role: .destructive) {
                                        state.hideApp(entry)
                                    } label: {
                                        Label(L10n.t("隐藏此软件", "Hide This App"),
                                              systemImage: "eye.slash")
                                    }
                                }
                                if entry.rawUpdateInfo != nil {
                                    if entry.updateIgnored {
                                        Button {
                                            state.unignoreUpdate(entry)
                                        } label: {
                                            Label(L10n.t("取消忽略此版本", "Unignore This Version"),
                                                  systemImage: "bell")
                                        }
                                    } else {
                                        Button {
                                            state.ignoreUpdate(entry)
                                        } label: {
                                            Label(L10n.t("忽略此版本", "Ignore This Version"),
                                                  systemImage: "bell.slash")
                                        }
                                    }
                                }
                            }
                    }
                    ForEach(selectedCategory == Self.installedCategory ? derived.localInstalled : [], id: \.bundlePath) { app in
                        LocalInstalledCard(app: app) {
                            guard Date() >= suppressCardActionsUntil
                            else { return }
                            selectedLocalApp = app
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .refreshable {
                // Unstructured task so SwiftUI cancelling the
                // refreshable task cannot abort the fetches.
                await Task {
                    async let apps: Void = state.load(forceNetwork: true)
                    async let catalog: Void = pluginStore.refresh(force: true)
                    _ = await (apps, catalog)
                }.value
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { _ in dismissKeyboardIfSearchEmpty() }
            )
            .overlay(alignment: .bottom) {
                if !state.errors.isEmpty {
                    Text(L10n.t("\(state.errors.count) 个源读取失败，下拉可重试", "\(state.errors.count) source(s) failed to load — pull to retry"))
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, 8)
                }
            }
        }
    }

    /// Card install button: install/update jumps straight to LiveContainer;
    /// an up-to-date installed app (or one without a download link) opens
    /// the detail sheet instead.
    private func install(_ entry: AppEntry) {
        // Never install from a category swipe's touch-up.
        guard Date() >= suppressCardActionsUntil else { return }
        // An in-flight download / ready file takes the tap first
        // (cancel / install), even for an up-to-date installed app.
        let phase = downloads.phase(for: entry.app.bundleIdentifier)
        if phase == nil, entry.isInstalled, entry.updateInfo == nil {
            selectedEntry = entry
        } else if let downloadURL = entry.downloadURL {
            InstallFlow.start(
                bundleIdentifier: entry.app.bundleIdentifier,
                downloadURL: downloadURL,
                noteLaunched: {
                    state.noteInstallLaunched(
                        bundleIdentifier: entry.app.bundleIdentifier,
                        expectedVersion: entry.latestVersion?.version,
                        expectedBuildVersion: entry.latestVersion?.buildVersion)
                },
                onFailure: { installFailureEntry = entry })
        } else {
            selectedEntry = entry
        }
    }

    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button(L10n.t("管理源", "Manage Sources")) { showingAddSource = true }
                Button(L10n.t("重试", "Retry")) { Task { await state.load(forceNetwork: true) } }
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Circular download progress: accent ring with the percentage in
/// the middle. Fraction 0 means no Content-Length (progress
/// unknown), so the ring spins as an indeterminate arc instead of
/// sitting at 0%.
