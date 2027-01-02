import Combine
import SwiftUI
import UIKit

/// Called from the constructor (see DylibBootstrap.m) when placed
/// in Tweaks/UIAddOns. The host caches the controller, so this
/// runs once per window.
@_cdecl("LCSourcesPlusStart")
public func lcSourcesPlusStart() {
    MainActor.assumeIsolated {
        SourcesPlusCoordinator.shared.start()
    }
}

@_cdecl("LCSourcesPlusAddOnTabViewController")
public func lcSourcesPlusAddOnTabViewController() -> UIViewController {
    MainActor.assumeIsolated {
        SourcesPlusCoordinator.shared.makeTabViewController()
    }
}

/// 源+ tab lifecycle: data layer setup, update badge on the tab
/// item, refresh on tab entry / foreground. Sources are managed
/// by the plugin itself (no sync with LiveContainer's list).
@MainActor
final class SourcesPlusCoordinator {
    static let shared = SourcesPlusCoordinator()

    private var started = false
    private weak var hostingController: SourcesPlusHostingController?
    private var updateCountCancellable: AnyCancellable?
    private var didInitialLoad = false
    private var badgeColorRetry: Task<Void, Never>?

    private init() {}

    /// Early start from the constructor: badge works before the
    /// tab is ever opened.
    private(set) var safeMode = false

    func start() {
        guard !started else { return }
        started = true
        safeMode = SafeMode.begin()
        if safeMode {
            // Safe mode: no network refresh, no plugin scan,
            // no install hook. Tab shows SafeModeView only.
            return
        }
        // Surviving 8s counts as a finished launch. Waiting for
        // the first full load / backgrounding misfired when the
        // user opened a guest (ending this process) right away;
        // a crash-on-launch still lands inside the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            SafeMode.succeeded()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(appBackgrounded),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(sceneBecameAvailable),
            name: UIScene.didActivateNotification, object: nil)
        // Host posts this on visibility changes / add-on actions;
        // install/uninstall still rely on tab-entry refresh.
        NotificationCenter.default.addObserver(
            self, selector: #selector(appListChanged),
            name: Notification.Name("LCUIAppListDidChangeNotification"), object: nil)
        DownloadManager.shared.cleanupStaleDownloads()
        // Badge = app updates + plugin updates (approved newer
        // version for a plugin we installed). Plugin catalog loads
        // cache-first from the constructor path, so the badge is
        // right before the tab is ever opened.
        updateCountCancellable = AppState.shared.$updateCount
            .combineLatest(PluginCatalogStore.shared.$pluginUpdateCount)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] appCount, pluginCount in
                self?.applyBadge(count: appCount + pluginCount,
                                 hasPluginUpdate: pluginCount > 0)
            }
        Task { await PluginCatalogStore.shared.loadIfNeeded() }
        refreshBadgeIfStale()
        SilentInstall.shared.start()
    }

    func makeTabViewController() -> UIViewController {
        start()
        let hosting = SourcesPlusHostingController(
            rootView: safeMode
                ? AnyView(SafeModeView())
                : AnyView(ContentView()
                    .environmentObject(AppState.shared)))
        hosting.view.backgroundColor = .systemGroupedBackground
        hosting.onWillAppear = { [weak self] in
            self?.refreshOnEnter()
            self?.applyBadge(
                count: AppState.shared.updateCount
                    + PluginCatalogStore.shared.pluginUpdateCount,
                hasPluginUpdate:
                    PluginCatalogStore.shared.pluginUpdateCount > 0)
        }
        hosting.onWillDisappear = {
            NotificationCenter.default.post(
                name: Notification.Name("SourcesPlusTabWillHide"), object: nil)
        }
        hostingController = hosting
        return hosting
    }

    @objc private func appBackgrounded() {
        SafeMode.succeeded()
    }

    @objc private func appListChanged() {
        guard !safeMode else { return }
        Task { await AppState.shared.load() }
    }

    @objc private func sceneBecameAvailable() {
        if let hosting = hostingController,
           hosting.tabBarController?.selectedViewController === hosting {
            refreshOnEnter()
        } else {
            refreshBadgeIfStale()
            applyBadge(count: AppState.shared.updateCount
                + PluginCatalogStore.shared.pluginUpdateCount,
                hasPluginUpdate:
                    PluginCatalogStore.shared.pluginUpdateCount > 0)
        }
    }

    private func refreshOnEnter() {
        guard !safeMode else { return }
        if didInitialLoad {
            Task {
                async let apps: Void =
                    AppState.shared.handleSceneBecameActive()
                async let catalog: Void =
                    PluginCatalogStore.shared.refreshIfStale()
                _ = await (apps, catalog)
            }
        } else {
            didInitialLoad = true
            Task { await AppState.shared.load() }
        }
    }

    private func refreshBadgeIfStale() {
        guard !safeMode else { return }
        if didInitialLoad {
            Task { await AppState.shared.loadIfStale(minInterval: 30 * 60) }
        } else {
            didInitialLoad = true
            Task { await AppState.shared.load() }
        }
    }

    /// Badge colour distinguishes the update source: orange
    /// when a plugin update is pending (even if app updates
    /// also exist), red for app updates only.
    private func applyBadge(count: Int, hasPluginUpdate: Bool) {
        let color: UIColor = hasPluginUpdate ? .systemOrange : .systemRed
        if !setOfficialBadge(count) {
            // Older nightlies without the badge API: set it
            // directly on our tab item by title (verified on
            // device).
            for item in ownTabItems() {
                item.badgeValue = count > 0 ? "\(count)" : nil
            }
        }
        // The official API only carries the badge text, so set
        // the colour on the tab item itself afterwards. Also
        // colour our hosting controller's own tab item, which
        // exists before the host puts it in a tab bar.
        hostingController?.tabBarItem.badgeColor = color
        let items = ownTabItems()
        for item in items {
            item.badgeColor = color
        }
        if items.isEmpty {
            // Cold start: badge set from the constructor before
            // any window/tab bar exists, so it would show the
            // default red until the tab is opened. Retry until
            // the tab item is reachable (bounded), re-checking
            // the current counts each time so a stale colour
            // never sticks.
            badgeColorRetry?.cancel()
            badgeColorRetry = Task { [weak self] in
                for _ in 0..<40 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard let self, !Task.isCancelled else { return }
                    let items = self.ownTabItems()
                    if !items.isEmpty {
                        let pluginCount =
                            PluginCatalogStore.shared.pluginUpdateCount
                        let color: UIColor = pluginCount > 0
                            ? .systemOrange : .systemRed
                        self.hostingController?.tabBarItem
                            .badgeColor = color
                        for item in items { item.badgeColor = color }
                        return
                    }
                }
            }
        } else {
            badgeColorRetry?.cancel()
            badgeColorRetry = nil
        }
    }

    /// Our tab item(s), found via the hosting controller when
    /// available, else by scanning window tab bars by title.
    private func ownTabItems() -> [UITabBarItem] {
        var items = hostingController?.tabBarController?.tabBar.items ?? []
        if items.isEmpty {
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                for window in windowScene.windows {
                    collectTabItems(in: window, into: &items)
                }
            }
        }
        return items.filter { $0.title == "源+" || $0.title == "Sources+" }
    }

    private func collectTabItems(in view: UIView,
                                 into items: inout [UITabBarItem]) {
        if let tabBar = view as? UITabBar {
            items.append(contentsOf: tabBar.items ?? [])
        }
        for subview in view.subviews {
            collectTabItems(in: subview, into: &items)
        }
    }

    private func setOfficialBadge(_ count: Int) -> Bool {
        let selector = NSSelectorFromString("setBadge:forTab:")
        guard let cls = NSClassFromString("LCUITweakHelper"),
              let method = class_getClassMethod(cls, selector) else { return false }
        typealias Fn = @convention(c) (AnyClass, Selector, NSString?, NSString) -> Bool
        let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let text = count > 0 ? "\(count)" as NSString : nil
        return fn(cls, selector, text, "sourcesplus")
    }
}

final class SourcesPlusHostingController: UIHostingController<AnyView> {
    var onWillAppear: (() -> Void)?
    var onWillDisappear: (() -> Void)?

    init(rootView: some View) {
        super.init(rootView: AnyView(rootView))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        onWillAppear?()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        onWillDisappear?()
    }
}
