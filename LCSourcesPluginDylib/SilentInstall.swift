import Foundation
import UIKit

/// Silent overwrite update: when enabled, a plugin-initiated
/// update handoff auto-chooses LiveContainer's replace option
/// under strict checks, then returns to the Sources+ tab when
/// the installed model object is replaced. Any mismatch leaves
/// the official prompt untouched.
@MainActor
final class SilentInstall {
    static let shared = SilentInstall()
    static let defaultsKey = "SilentInstallEnabled"

    private struct Armed {
        let bundleIdentifier: String
        let expectedPath: String
        let model: AnyObject
        var deadline: Date
        var autoChosen = false
        var userSwitchedTab = false
        /// Models present when armed (held to keep identity valid).
        var before: [AnyObject] = []
    }

    private var armed: Armed?
    private var coverWindow: UIWindow?
    private var coverShownAt = Date()
    private weak var coverStack: UIStackView?
    private weak var coverRing: CAShapeLayer?
    private weak var coverArc: CALayer?
    private weak var coverStatus: UILabel?
    private var pollTimer: Timer?
    private var hookInstalled = false

    private init() {}

    func start() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(handoff(_:)),
            name: Notification.Name("SourcesPlusInstallHandoff"), object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(tabChanged(_:)),
            name: Notification.Name("LCUITabSelectionDidChangeNotification"),
            object: nil)
        installPresentHook()
        DownloadManager.shared.isInstallBusy = { [weak self] in
            self?.armed.map { Date() < $0.deadline } ?? false
        }
    }

    private func disarm() {
        if let armed {
            DownloadManager.shared.clearReady(armed.bundleIdentifier)
        }
        armed = nil
        hideCover()
        stopPolling()
        DownloadManager.shared.dropWaiting()
    }

    // MARK: Arming

    @objc private func handoff(_ note: Notification) {
        guard AppDefaults.store.bool(forKey: Self.defaultsKey),
              let bundleID = note.userInfo?["bundleIdentifier"] as? String,
              let url = note.userInfo?["downloadURL"] as? URL
        else { return }
        // Cover first, before any checks, so the tab jump underneath
        // is never visible; removed below if not eligible.
        let entry = AppState.shared.entries.first {
            $0.app.bundleIdentifier.lowercased() == bundleID.lowercased()
        }
        showCover(appName: entry?.app.name, iconURL: entry?.iconURL)
        // Arm only for the latest version of a real update, so an
        // older version row can never downgrade silently.
        guard let target = AppState.shared.entries.first(where: {
            $0.app.bundleIdentifier.lowercased() == bundleID.lowercased()
                && $0.downloadURL == url
                && ($0.updateInfo != nil || !$0.isInstalled)
        }) else { hideCover(); return }
        // Origin guard: a silent overwrite must come from the same
        // source the installed copy came from (same bundle ID may
        // be another author's modified build). Unknown origin is
        // allowed only when one enabled source lists the app;
        // otherwise the official replace prompt stays. New
        // installs overwrite nothing and keep the return-to-tab.
        if target.isInstalled {
            let sourceCount = Set(AppState.shared.entries.filter {
                $0.app.bundleIdentifier.lowercased()
                    == bundleID.lowercased()
            }.map { SourceURLNormalizer.normalized($0.sourceURL) }).count
            guard OriginMatch.allowsSilent(target.originMatch,
                                           sourceCount: sourceCount)
            else { hideCover(); return }
        }
        // Count every copy, visible and hidden.
        let copies = Self.allModels().filter {
            Self.bundleIdentifier(of: $0)?.lowercased() == bundleID.lowercased()
        }
        if copies.isEmpty {
            // New install: no replace prompt; just return to
            // Sources+ once the model appears.
            armed = Armed(bundleIdentifier: bundleID, expectedPath: "",
                          model: NSObject(),
                          deadline: Date().addingTimeInterval(300),
                          autoChosen: true)
        } else {
            guard copies.count == 1, let model = copies.first,
                  let path = Self.relativeBundlePath(of: model)
            else { hideCover(); return }
            armed = Armed(bundleIdentifier: bundleID, expectedPath: path,
                          model: model,
                          deadline: Date().addingTimeInterval(90))
        }
        armed?.before = Self.allModels()
        selectTab("apps")
        startPolling()
    }

    @objc private func tabChanged(_ note: Notification) {
        guard armed != nil, let tag = note.object as? String else { return }
        if tag != "apps" && tag != "sourcesplus" {
            armed?.userSwitchedTab = true
        }
    }

    // MARK: Alert auto-choice

    fileprivate func presented(_ vc: UIViewController) {
        guard var current = armed, Date() < current.deadline else {
            if armed != nil { disarm() }
            return
        }
        guard let alert = vc as? UIAlertController else { return }
        if current.autoChosen {
            // Any later alert is an error/result: stay and show it.
            disarm()
            return
        }
        let actions = alert.actions
        guard alert.preferredStyle == .alert, actions.count == 3,
              actions.map(\.style.rawValue).sorted() == [0, 1, 2],
              let target = actions.first(where: { $0.style == .destructive }),
              target.title == current.expectedPath,
              target.responds(to: NSSelectorFromString("handler")),
              let block = target.value(forKey: "handler") else {
            // Unexpected alert (e.g. an error): give up for good.
            disarm()
            return
        }
        current.autoChosen = true
        // Signing a large app can take minutes.
        current.deadline = Date().addingTimeInterval(300)
        armed = current
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        // Let the alert finish presenting before choosing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            // LC's handler dismisses the alert itself.
            unsafeBitCast(block as AnyObject, to: Handler.self)(target)
        }
    }

    // MARK: Completion polling

    private func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in SilentInstall.shared.poll() }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func poll() {
        guard let current = armed else { stopPolling(); return }
        if Date() >= current.deadline {
            disarm()
            return
        }
        guard current.autoChosen else { return }
        let replacement: AnyObject?
        if current.expectedPath.isEmpty {
            // Source metadata can carry a wrong bundle ID; any newly
            // appearing app also counts as completion.
            let models = Self.allModels()
            let added = models.filter { model in
                !current.before.contains { $0 === model }
            }
            replacement = models.first {
                Self.bundleIdentifier(of: $0)?.lowercased()
                    == current.bundleIdentifier.lowercased()
            } ?? (added.count == 1 ? added.first : nil)
        } else {
            replacement = Self.allModels().first {
                Self.relativeBundlePath(of: $0) == current.expectedPath
            }
        }
        if let replacement, replacement !== current.model {
            if let actual = Self.bundleIdentifier(of: replacement) {
                BundleIDAliases.learn(
                    source: current.bundleIdentifier, actual: actual)
            }
            let shouldReturn = !current.userSwitchedTab
            armed = nil
            stopPolling()
            if shouldReturn { selectTab("sourcesplus") }
            Task {
                // Refresh before the cover fades so the revealed page
                // already shows the installed state / learned alias.
                await AppState.shared.load()
                finishCover()
                // Give LC a moment to leave its installing state.
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if shouldReturn {
                    DownloadManager.shared.installNext()
                } else {
                    DownloadManager.shared.dropWaiting()
                }
            }
        }
    }

    // MARK: Cover window

    /// Full-screen cover in its own window: LC switches tabs and
    /// presents its replace prompt underneath, the hook auto-chooses,
    /// and the user never sees the jump. A separate window does not
    /// affect LC's presenter checks.
    private func showCover(appName: String?, iconURL: URL?) {
        guard coverWindow == nil,
              let scene = UIApplication.shared.connectedScenes
                  .first(where: { $0.activationState == .foregroundActive })
                  as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: 1999)
        let vc = UIViewController()
        // Blurred snapshot of the current screen as backdrop.
        if let key = scene.windows.first(where: { $0.isKeyWindow }) {
            let renderer = UIGraphicsImageRenderer(bounds: key.bounds)
            let shot = renderer.image { _ in
                key.drawHierarchy(in: key.bounds, afterScreenUpdates: false)
            }
            let imageView = UIImageView(image: shot)
            imageView.frame = key.bounds
            imageView.contentMode = .scaleAspectFill
            vc.view.addSubview(imageView)
            let blur = UIVisualEffectView(
                effect: UIBlurEffect(style: .systemMaterial))
            blur.frame = key.bounds
            vc.view.addSubview(blur)
        } else {
            vc.view.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        }
        // Center glass card: icon, name, spinner.
        let card = UIVisualEffectView(
            effect: UIBlurEffect(style: .systemThinMaterial))
        card.layer.cornerRadius = 24
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView()
        icon.contentMode = .scaleAspectFill
        icon.layer.cornerRadius = 14
        icon.clipsToBounds = true
        icon.backgroundColor = .tertiarySystemFill
        icon.translatesAutoresizingMaskIntoConstraints = false
        if let iconURL {
            Task {
                if let (data, _) = try? await SourceService.imageSession
                    .data(from: iconURL),
                   let image = UIImage(data: data) {
                    icon.image = image
                }
            }
        }
        let name = UILabel()
        name.text = appName ?? L10n.t("应用", "App")
        name.font = .preferredFont(forTextStyle: .headline)
        name.textAlignment = .center
        let status = UILabel()
        status.text = L10n.t("正在安装…", "Installing…")
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.textColor = .secondaryLabel
        status.textAlignment = .center
        let ringView = UIView()
        ringView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            ringView.widthAnchor.constraint(equalToConstant: 52),
            ringView.heightAnchor.constraint(equalToConstant: 52),
        ])
        // Static dashed ring.
        let ring = CAShapeLayer()
        ring.frame = CGRect(x: 0, y: 0, width: 52, height: 52)
        ring.path = UIBezierPath(
            arcCenter: CGPoint(x: 26, y: 26), radius: 21,
            startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor(red: 0.145, green: 0.569, blue: 1, alpha: 1).cgColor
        ring.lineWidth = 3
        ring.lineCap = .round
        ring.lineDashPattern = [5, 5.15]
        ringView.layer.addSublayer(ring)
        // Inner gradient arc orbiting clockwise inside the dashed ring.
        let arcBox = CALayer()
        arcBox.frame = CGRect(x: 0, y: 0, width: 52, height: 52)
        let arcMask = CAShapeLayer()
        arcMask.frame = arcBox.bounds
        arcMask.path = UIBezierPath(
            arcCenter: CGPoint(x: 26, y: 26), radius: 14,
            startAngle: -.pi / 2, endAngle: 0, clockwise: true).cgPath
        arcMask.fillColor = UIColor.clear.cgColor
        arcMask.strokeColor = UIColor.black.cgColor
        arcMask.lineWidth = 3.5
        arcMask.lineCap = .round
        let gradient = CAGradientLayer()
        gradient.frame = arcBox.bounds
        gradient.colors = [
            UIColor(red: 0.145, green: 0.569, blue: 1, alpha: 1).cgColor,
            UIColor(red: 0.145, green: 0.569, blue: 1, alpha: 0).cgColor,
        ]
        gradient.startPoint = CGPoint(x: 0.77, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 0.23)
        gradient.mask = arcMask
        arcBox.addSublayer(gradient)
        ringView.layer.addSublayer(arcBox)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = Double.pi * 2
        spin.duration = 1.6
        spin.repeatCount = .infinity
        arcBox.add(spin, forKey: "spin")
        let stack = UIStackView(
            arrangedSubviews: [icon, name, status, ringView])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)
        vc.view.addSubview(card)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
            stack.topAnchor.constraint(
                equalTo: card.contentView.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(
                equalTo: card.contentView.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(
                equalTo: card.contentView.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(
                equalTo: card.contentView.trailingAnchor, constant: -32),
            card.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor),
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        coverStack = stack
        coverRing = ring
        coverArc = arcBox
        coverStatus = status
        vc.view.addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(coverTapped)))
        coverShownAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            [weak self, weak window, weak status] in
            guard let window, self?.coverWindow === window else { return }
            status?.text = L10n.t("仍在安装，点按可隐藏",
                                  "Still installing, tap to hide")
        }
        window.rootViewController = vc
        window.isHidden = false
        coverWindow = window
    }

    /// Escape hatch: the install and auto-return carry on.
    @objc private func coverTapped() {
        if Date().timeIntervalSince(coverShownAt) >= 8 { hideCover() }
    }

    private func hideCover() {
        coverWindow?.isHidden = true
        coverWindow = nil
        coverStack = nil
        coverRing = nil
        coverStatus = nil
    }

    /// Success: spinner becomes a green check (circle + tick drawn in,
    /// like Apple Pay), holds briefly, then the cover fades out. The tab
    /// switch back already happened underneath, so no jump is visible.
    private func finishCover() {
        guard let window = coverWindow else { return }
        coverWindow = nil
        let ring = coverRing
        let status = coverStatus
        coverStack = nil
        coverRing = nil
        coverStatus = nil
        status?.text = L10n.t("安装完成", "Installed")
        if let ring {
            coverArc?.removeFromSuperlayer()
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.3)
            ring.lineDashPattern = nil
            ring.strokeColor = UIColor.systemGreen.cgColor
            CATransaction.commit()
            let tick = CAShapeLayer()
            tick.frame = ring.frame
            let tickPath = UIBezierPath()
            tickPath.move(to: CGPoint(x: 16, y: 27))
            tickPath.addLine(to: CGPoint(x: 23, y: 34))
            tickPath.addLine(to: CGPoint(x: 37, y: 18))
            tick.path = tickPath.cgPath
            tick.fillColor = UIColor.clear.cgColor
            tick.strokeColor = UIColor.systemGreen.cgColor
            tick.lineWidth = 4
            tick.lineCap = .round
            tick.lineJoin = .round
            tick.strokeEnd = 0
            ring.superlayer?.addSublayer(tick)
            let tickDraw = CABasicAnimation(keyPath: "strokeEnd")
            tickDraw.fromValue = 0
            tickDraw.toValue = 1
            tickDraw.duration = 0.25
            tickDraw.beginTime = CACurrentMediaTime() + 0.15
            tickDraw.timingFunction = CAMediaTimingFunction(name: .easeOut)
            tickDraw.fillMode = .both
            tickDraw.isRemovedOnCompletion = false
            tick.add(tickDraw, forKey: "draw")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            UIView.animate(withDuration: 0.25, animations: {
                window.alpha = 0
            }, completion: { _ in
                window.isHidden = true
            })
        }
    }

    // MARK: Completion polling


    // MARK: Host runtime access

    private func selectTab(_ tag: String) {
        let selector = NSSelectorFromString("selectTab:")
        guard let cls = NSClassFromString("LCUITweakHelper"),
              let method = class_getClassMethod(cls, selector) else { return }
        typealias Fn = @convention(c) (AnyClass, Selector, NSString) -> Bool
        _ = unsafeBitCast(method_getImplementation(method), to: Fn.self)(
            cls, selector, tag as NSString)
    }

    private static func allModels() -> [AnyObject] {
        guard let cls = NSClassFromString("LCUITweakHelper") else { return [] }
        typealias Fn = @convention(c) (AnyClass, Selector) -> NSArray
        var result: [AnyObject] = []
        for name in ["apps", "hiddenApps"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getClassMethod(cls, selector) else { return [] }
            let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
            result += fn(cls, selector) as [AnyObject]
        }
        return result
    }

    private static func appInfo(of model: AnyObject) -> NSObject? {
        model.value(forKey: "appInfo") as? NSObject
    }

    private static func bundleIdentifier(of model: AnyObject) -> String? {
        appInfo(of: model)?.perform(NSSelectorFromString("bundleIdentifier"))?
            .takeUnretainedValue() as? String
    }

    private static func relativeBundlePath(of model: AnyObject) -> String? {
        appInfo(of: model)?.value(forKey: "relativeBundlePath") as? String
    }

    // MARK: Present hook

    private func installPresentHook() {
        guard !hookInstalled else { return }
        hookInstalled = true
        let original = #selector(UIViewController.present(_:animated:completion:))
        let swizzled = #selector(UIViewController.sourcesPlus_present(_:animated:completion:))
        guard let originalMethod = class_getInstanceMethod(UIViewController.self, original),
              let swizzledMethod = class_getInstanceMethod(UIViewController.self, swizzled)
        else { return }
        method_exchangeImplementations(originalMethod, swizzledMethod)
    }
}

extension UIViewController {
    @objc func sourcesPlus_present(_ vc: UIViewController, animated: Bool,
                                   completion: (() -> Void)? = nil) {
        // After the exchange this calls the original implementation.
        sourcesPlus_present(vc, animated: animated, completion: completion)
        Task { @MainActor in SilentInstall.shared.presented(vc) }
    }
}
