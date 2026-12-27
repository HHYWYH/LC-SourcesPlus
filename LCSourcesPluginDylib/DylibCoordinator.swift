import Combine
import SwiftUI
import UIKit

/// Called from the dylib constructor (see DylibBootstrap.m) in every
/// process LiveContainer injects global tweaks into.
/// Called from the constructor when placed in Tweaks/UIAddOns:
/// builds the dedicated 源+ tab. The host caches the controller,
/// so this runs once per window.
@_cdecl("LCSourcesPluginAddOnTabViewController")
public func lcsourcesPluginAddOnTabViewController() -> UIViewController {
    MainActor.assumeIsolated {
        DylibCoordinator.shared.makeAddOnTabViewController()
    }
}

@_cdecl("LCSourcesPluginDylibStart")
public func lcsourcesPluginDylibStart() {
    // Host check first: in a guest app this returns immediately and
    // nothing is installed — no timer, no observers, no UI.
    guard DylibCoordinator.isLiveContainerHost else { return }
    DispatchQueue.main.async {
        DylibCoordinator.shared.start()
    }
}

/// Mounts the source-browser overlay on LiveContainer's Sources tab.
///
/// Event-driven only (no polling timer anywhere):
/// - UIScene connect/activate notifications locate the tab bar
///   controller once LiveContainer's window exists.
/// - KVO on `UITabBarController.selectedIndex` (plus
///   `selectedViewController` as a fallback signal) shows/hides the
///   overlay as the user switches tabs, and triggers the
///   installed-scan + throttled source refresh on entering Sources.
/// - `UserDefaults.didChangeNotification` on the host defaults
///   reloads when sources are added/removed on LC's native page.
/// - A throttled background check keeps an update-count badge on
///   the Sources tab item, visible without opening the tab.
@MainActor
final class DylibCoordinator {
    static let shared = DylibCoordinator()

    /// True only in the LiveContainer host process.
    ///
    /// In a guest app, LiveContainer spoofs the main bundle to the
    /// guest's own bundle, so the bundle-id check already fails there.
    /// The LC_HOME_PATH vs HOME check is a second guard: in the host
    /// they are the same directory, in a guest LC_HOME_PATH points at
    /// LiveContainer's home while HOME is the guest container.
    /// (SideStore-signed LiveContainer bundle ids look like
    /// `com.kdt.livecontainer.<team>`, hence `contains`.)
    nonisolated static var isLiveContainerHost: Bool {
        let bundleID = Bundle.main.bundleIdentifier?.lowercased() ?? ""
        guard bundleID.contains("livecontainer") else { return false }
        let environment = ProcessInfo.processInfo.environment
        if let lcHome = environment["LC_HOME_PATH"],
           let home = environment["HOME"],
           lcHome != home {
            return false
        }
        return true
    }

    private var started = false
    /// True when running as an official Add-on tab instead of the
    /// overlay on the native Sources tab.
    private var isAddOnMode = false
    private weak var addOnHostingController: AddOnHostingController?
    private weak var tabBarController: UITabBarController?
    private var selectedIndexObservation: NSKeyValueObservation?
    private var selectedControllerObservation: NSKeyValueObservation?
    private var hostingController: OverlayHostingController?
    /// Full-frame background behind the overlay, covering the strip
    /// above the safe area that the hosting view no longer occupies.
    private var overlayBackgroundView: UIView?
    /// Index of LC's Sources tab, identified by title when possible
    /// (see `identifySourcesTabIndex`), not just assumed to be 0.
    private var sourcesTabIndex = 0
    /// Last tab index we reacted to; dedupes the two KVO signals.
    private var lastKnownSelectedIndex: Int?
    private var updateCountCancellable: AnyCancellable?
    private var defaultsReloadTask: Task<Void, Never>?
    /// User tapped "LC 原生源页": keep the overlay hidden until they
    /// leave the Sources tab and come back.
    private var hiddenForThisVisit = false
    private var didInitialLoad = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        commonSetup()
        // The window may already exist (tweak loaded into a running
        // host, or scene activated before we registered).
        attachIfPossible()
        // Migrate pre-1.16.1 manually added sources into
        // LiveContainer's own list (confirmed one by one).
        Task { @MainActor in
            await AppState.shared.migrateManualSourcesToLiveContainer()
        }
    }

    /// Add-on placement: same data layer and badge, but the UI is
    /// a real tab the host owns — no KVO, no overlay mounting, no
    /// floating native-page button (the native page is its own tab;
    /// the menu entry jumps via selectTab).
    func makeAddOnTabViewController() -> UIViewController {
        isAddOnMode = true
        if !started {
            started = true
            commonSetup()
            Task { @MainActor in
                await AppState.shared.migrateManualSourcesToLiveContainer()
            }
        }
        let rootView = DylibRootView(state: AppState.shared, metrics: metrics,
                                     showNativeButton: false) {}
        let hosting = AddOnHostingController(rootView: rootView)
        hosting.view.backgroundColor = .systemGroupedBackground
        hosting.onWillAppear = { [weak self] in
            self?.refreshOnEnter()
            self?.applyBadge(count: AppState.shared.updateCount)
        }
        hosting.onWillDisappear = {
            NotificationCenter.default.post(
                name: Notification.Name("LCSOverlayWillHide"), object: nil)
        }
        addOnHostingController = hosting
        return hosting
    }

    private func commonSetup() {
        SourceService.configureSharedURLCache()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(sceneBecameAvailable),
            name: UIScene.didActivateNotification, object: nil)
        center.addObserver(
            self, selector: #selector(sceneBecameAvailable),
            name: UIScene.willConnectNotification, object: nil)
        // Sources added/removed on LC's native page write the host
        // defaults; reload so the overlay matches without waiting
        // for the next tab entry. Filtered to the standard defaults
        // (our own suite posts with itself as the object).
        center.addObserver(
            self, selector: #selector(hostDefaultsChanged(_:)),
            name: UserDefaults.didChangeNotification,
            object: UserDefaults.standard)
        // Route B: clear stale self-downloaded IPAs from previous
        // sessions (ready files of this session are kept).
        DownloadManager.shared.cleanupStaleDownloads()
        updateCountCancellable = AppState.shared.$updateCount
            .receive(on: DispatchQueue.main)
            .sink { [weak self] count in
                self?.applyBadge(count: count)
            }
        center.addObserver(
            self, selector: #selector(openNativeSources),
            name: Notification.Name("LCSOpenNativeSources"), object: nil)
    }

    @objc private func sceneBecameAvailable() {
        if isAddOnMode {
            // Foregrounding while the 源+ tab is showing counts as
            // entering it; otherwise just keep the badge honest.
            if let hosting = addOnHostingController,
               hosting.tabBarController?.selectedViewController === hosting {
                refreshOnEnter()
            } else {
                refreshBadgeIfStale()
            }
            return
        }
        attachIfPossible()
        // Re-entering the foreground on the Sources tab: refresh the
        // installed scan (e.g. returning after an install).
        if isSourcesTabSelected, hostingController?.view.isHidden == false {
            refreshOnEnter()
        } else {
            // Keep the Sources-tab badge honest without a network
            // fetch on every foregrounding.
            refreshBadgeIfStale()
        }
    }

    @objc private func hostDefaultsChanged(_ notification: Notification) {
        // didChange fires for every host-defaults write; only react
        // when the source list itself actually changed, debounced.
        let current = LiveContainerDiscovery.hostSourceURLs() ?? []
        // AppState.sourceURLs also includes manually added sources;
        // exclude those so they do not look like a host-side change.
        let known = Set(AppState.shared.sourceURLs)
            .subtracting(LiveContainerDiscovery.manualSourceURLs)
        guard Set(current) != known else { return }
        defaultsReloadTask?.cancel()
        defaultsReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.didInitialLoad = true
            await AppState.shared.load()
        }
    }

    // MARK: Tab bar discovery

    private func attachIfPossible() {
        // Re-attach if LC rebuilt its interface (old controller gone
        // or no longer in a window).
        if let existing = tabBarController, existing.view.window != nil {
            return
        }
        guard let found = Self.findTabBarController() else { return }
        tabBarController = found
        sourcesTabIndex = Self.identifySourcesTabIndex(in: found)
        lastKnownSelectedIndex = nil
        selectedIndexObservation = found.observe(
            \.selectedIndex, options: [.initial, .new]
        ) { [weak self] _, _ in
            Task { @MainActor in self?.tabSelectionChanged() }
        }
        // Fallback signal: SwiftUI's TabView does not always drive
        // selectedIndex through KVO, but selectedViewController
        // changes on every tab switch.
        selectedControllerObservation = found.observe(
            \.selectedViewController, options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor in self?.tabSelectionChanged() }
        }
        applyBadge(count: AppState.shared.updateCount)
        refreshBadgeIfStale()
    }

    /// Identify the Sources tab by its title so an LC update that
    /// reorders tabs does not break the overlay. Falls back to 0,
    /// LC's long-standing layout (Sources / Apps / Tweaks / Settings).
    private static func identifySourcesTabIndex(
        in tabBarController: UITabBarController
    ) -> Int {
        let titles: Set<String> = ["源", "Sources", "Source"]
        if let items = tabBarController.tabBar.items,
           let index = items.firstIndex(where: {
               titles.contains($0.title ?? "")
           }) {
            return index
        }
        return 0
    }

    private static func findTabBarController() -> UITabBarController? {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let root = window.rootViewController,
                   let found = findTabBarController(in: root) {
                    return found
                }
            }
        }
        return nil
    }

    private static func findTabBarController(
        in viewController: UIViewController
    ) -> UITabBarController? {
        if let tabBarController = viewController as? UITabBarController {
            return tabBarController
        }
        for child in viewController.children {
            if let found = findTabBarController(in: child) { return found }
        }
        if let presented = viewController.presentedViewController {
            return findTabBarController(in: presented)
        }
        return nil
    }

    /// Primary LiveContainer tabs: Sources / Apps / Tweaks / Settings.
    /// Secondary instances hide Sources (and Tweaks), so requiring at
    /// least 4 tabs keeps the overlay out of LC2/LC3.
    private var isSourcesTabSelected: Bool {
        guard let tabBarController else { return false }
        let tabCount = tabBarController.tabBar.items?.count ?? 0
        return tabCount >= 4
            && tabBarController.selectedIndex == sourcesTabIndex
    }

    // MARK: Sources-tab update badge

    private func applyBadge(count: Int) {
        if isAddOnMode {
            // No badge API in the add-on interface, but setting it
            // directly on our tab item by title works (verified on
            // device 2026-12-27).
            let items = addOnHostingController?.tabBarController?.tabBar.items ?? []
            for item in items where item.title == "源+" || item.title == "Sources+" {
                item.badgeValue = count > 0 ? "\(count)" : nil
            }
            return
        }
        guard let tabBarController,
              let items = tabBarController.tabBar.items,
              items.indices.contains(sourcesTabIndex) else { return }
        items[sourcesTabIndex].badgeValue = count > 0 ? "\(count)" : nil
    }

    /// Background update check for the badge: first attach loads
    /// cache-first, later foregrounds refetch at most every 30 min.
    private func refreshBadgeIfStale() {
        let state = AppState.shared
        if didInitialLoad {
            Task { await state.loadIfStale(minInterval: 30 * 60) }
        } else {
            didInitialLoad = true
            Task { await state.load() }
        }
    }

    /// Menu entry "打开 LC 原生源页". Overlay mode: reveal the page
    /// under the overlay. Add-on mode: jump to the native tab via
    /// the host helper; if that tab is hidden or the built-in
    /// source add-on is disabled, say so instead of failing silently.
    @objc private func openNativeSources() {
        if !isAddOnMode {
            hiddenForThisVisit = true
            setOverlayHidden(true)
            return
        }
        if let helper = NSClassFromString("LCUITweakHelper") {
            let selector = NSSelectorFromString("selectTab:")
            if helper.responds(to: selector) {
                typealias SelectTabIMP = @convention(c) (AnyClass, Selector, NSString) -> Bool
                let imp = unsafeBitCast(helper.method(for: selector), to: SelectTabIMP.self)
                if imp(helper, selector, "sources") {
                    return
                }
            }
        }
        guard let hosting = addOnHostingController else { return }
        let alert = UIAlertController(
            title: L10n.t("打不开原生源页", "Couldn't Open Native Sources"),
            message: L10n.t("原生「源」标签可能被隐藏，或内置源 Add-on 已停用。请在设置里取消隐藏标签 / 启用内置源 Add-on 后重试。",
                            "The native Sources tab may be hidden, or the built-in source add-on is disabled. Unhide the tab / enable the add-on in Settings, then retry."),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.t("好", "OK"), style: .cancel))
        hosting.present(alert, animated: true)
    }

    // MARK: Overlay mount / visibility

    private func tabSelectionChanged() {
        guard let tabBarController else { return }
        // Both KVO signals fire per switch; react once.
        let index = tabBarController.selectedIndex
        guard index != lastKnownSelectedIndex else { return }
        lastKnownSelectedIndex = index
        if isSourcesTabSelected {
            if !hiddenForThisVisit {
                mountOverlayIfNeeded(in: tabBarController)
                setOverlayHidden(false)
                placeOverlay(in: tabBarController)
                refreshOnEnter()
            }
        } else {
            hiddenForThisVisit = false
            setOverlayHidden(true)
        }
    }

    private func setOverlayHidden(_ hidden: Bool) {
        if hidden {
            // Leaving the Sources tab: let the overlay dismiss the
            // keyboard if its search field is empty.
            NotificationCenter.default.post(
                name: Notification.Name("LCSOverlayWillHide"),
                object: nil)
        }
        hostingController?.view.isHidden = hidden
        overlayBackgroundView?.isHidden = hidden
    }

    private func mountOverlayIfNeeded(in tabBarController: UITabBarController) {
        guard hostingController == nil else { return }
        let background = UIView()
        background.backgroundColor = .systemGroupedBackground
        overlayBackgroundView = background
        let rootView = DylibRootView(state: AppState.shared, metrics: metrics) { [weak self] in
            self?.hiddenForThisVisit = true
            self?.setOverlayHidden(true)
        }
        let hosting = OverlayHostingController(rootView: rootView)
        hosting.view.backgroundColor = .systemGroupedBackground
        hosting.onLayout = { [weak self] in self?.updateBottomInset() }
        hostingController = hosting
        tabBarController.addChild(hosting)
        placeOverlay(in: tabBarController)
        hosting.didMove(toParent: tabBarController)
    }

    /// Puts the full-screen overlay above LC's page and below the tab bar.
    /// The floating tab bar may be nested inside a container view, so
    /// insert below whichever sibling actually contains it.
    private func placeOverlay(in tabBarController: UITabBarController) {
        guard let background = overlayBackgroundView,
              let overlay = hostingController?.view else { return }
        let tabBar = tabBarController.tabBar
        let page = tabBarController.selectedViewController?.viewIfLoaded

        // Climb from the tab bar until the parent also holds the page.
        var barBranch: UIView = tabBar
        while let parent = barBranch.superview,
              parent !== tabBarController.view,
              !(page?.isDescendant(of: parent) ?? false) {
            barBranch = parent
        }
        guard let container = barBranch.superview else { return }

        let moved = overlay.superview !== container
        container.insertSubview(background, belowSubview: barBranch)
        container.insertSubview(overlay, aboveSubview: background)
        if moved {
            background.translatesAutoresizingMaskIntoConstraints = false
            overlay.translatesAutoresizingMaskIntoConstraints = false
            let root: UIView = tabBarController.view
            NSLayoutConstraint.activate([
                background.topAnchor.constraint(equalTo: root.topAnchor),
                background.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                background.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                background.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                // Top stays on the safe area (toolbar below the status bar).
                overlay.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
                overlay.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                // Full bleed: content scrolls underneath the floating bar.
                overlay.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            ])
        }
        updateBottomInset()
    }

    /// Reserve the tab bar's height as safe area so the last card can
    /// scroll clear of it.
    private let metrics = OverlayMetrics()

    private func updateBottomInset() {
        guard let tabBarController, let hosting = hostingController else { return }
        let root: UIView = tabBarController.view
        let tabBar = tabBarController.tabBar
        let barTop = tabBar.convert(tabBar.bounds, to: root).minY
        // Window coordinates, matching SwiftUI's .global space.
        let barTopInWindow = tabBar.convert(tabBar.bounds, to: nil).minY
        if metrics.tabBarTop != barTopInWindow {
            metrics.tabBarTop = barTopInWindow
        }
        let inset = max(0, root.bounds.maxY - barTop - root.safeAreaInsets.bottom) + 8
        if abs(hosting.additionalSafeAreaInsets.bottom - inset) > 0.5 {
            hosting.additionalSafeAreaInsets.bottom = inset
        }
    }

    /// Entering the Sources tab: first time loads sources (cache-first),
    /// later entries re-scan installed apps and do the throttled
    /// source refresh — this is the dylib edition's update check.
    private func refreshOnEnter() {
        let state = AppState.shared
        if didInitialLoad {
            Task { await state.handleSceneBecameActive() }
        } else {
            didInitialLoad = true
            Task { await state.load() }
        }
    }
}

/// Reports layout passes (rotation, size changes) without polling.
final class OverlayHostingController: UIHostingController<DylibRootView> {
    var onLayout: (() -> Void)?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?()
    }
}

/// Add-on tab hosting: reports appearance so entering the tab
/// refreshes like entering the overlay did.
final class AddOnHostingController: UIHostingController<DylibRootView> {
    var onWillAppear: (() -> Void)?
    var onWillDisappear: (() -> Void)?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        onWillAppear?()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        onWillDisappear?()
    }
}

/// Overlay root: the same ContentView as the IPA edition, plus a
/// draggable button back to LiveContainer's native source page.
/// Add-on mode passes showNativeButton: false — the native page
/// is a separate tab there.
@MainActor
final class OverlayMetrics: ObservableObject {
    /// Top edge of the tab bar in window coordinates.
    @Published var tabBarTop = CGFloat.greatestFiniteMagnitude
}

struct DylibRootView: View {
    @ObservedObject var state: AppState
    @ObservedObject var metrics: OverlayMetrics
    var showNativeButton = true
    let onShowNativeSources: () -> Void

    var body: some View {
        ContentView()
            .environmentObject(state)
            .overlay {
                if showNativeButton {
                GeometryReader { geo in
                    // The overlay may extend behind the tab bar, so cut
                    // the movable area off above the bar. min() avoids
                    // subtracting twice if geo already excludes it.
                    let frame = geo.frame(in: .global)
                    let visible = min(frame.height,
                                      max(0, metrics.tabBarTop - 16 - frame.minY))
                    NativeSourcesButton(
                        area: CGSize(width: geo.size.width, height: visible),
                        action: onShowNativeSources)
                }
                }
            }
    }
}

/// Owns all drag state, so a drag only re-evaluates this view.
private struct NativeSourcesButton: View {
    let area: CGSize
    let action: () -> Void

    // Position as a 0...1 fraction of the movable area, so it survives
    // rotation and relaunch. Default: bottom trailing.
    @AppStorage("NativeButtonX", store: AppDefaults.store) private var x = 1.0
    @AppStorage("NativeButtonY", store: AppDefaults.store) private var y = 1.0
    @GestureState private var drag: CGSize?
    @State private var buttonSize = CGSize.zero

    var body: some View {
        let margin: CGFloat = 12
        let width = max(1, area.width - buttonSize.width - margin * 2)
        let height = max(1, area.height - buttonSize.height - margin)
        func clamp(_ v: CGFloat, _ limit: CGFloat) -> CGFloat { min(max(v, 0), limit) }
        let left = clamp(x * width + (drag?.width ?? 0), width)
        let top = clamp(y * height + (drag?.height ?? 0), height)

        return Label(L10n.t("LC 原生源页", "LC Sources"), systemImage: "eye.slash")
            .font(.footnote)
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            // No live blur while moving.
            .background(drag == nil
                ? AnyShapeStyle(.ultraThinMaterial)
                : AnyShapeStyle(Color(.secondarySystemBackground).opacity(0.92)),
                in: Capsule())
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { buttonSize = proxy.size }
                    .onChange(of: proxy.size) { buttonSize = $0 }
            })
            .contentShape(Capsule())
            .onTapGesture { action() }
            .gesture(
                // Global space: the button moves under the finger.
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        x = clamp(x * width + value.translation.width, width) / width
                        y = clamp(y * height + value.translation.height, height) / height
                    }
            )
            .accessibilityAddTraits(.isButton)
            .offset(x: margin + left, y: margin + top)
    }
}
