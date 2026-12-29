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
        let deadline: Date
        var autoChosen = false
        var userSwitchedTab = false
    }

    private var armed: Armed?
    private var coverWindow: UIWindow?
    private weak var coverStack: UIStackView?
    private weak var coverRing: CAShapeLayer?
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
        guard AppState.shared.entries.contains(where: {
            $0.app.bundleIdentifier.lowercased() == bundleID.lowercased()
                && $0.downloadURL == url
                && ($0.updateInfo != nil || !$0.isInstalled)
        }) else { hideCover(); return }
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
                          deadline: Date().addingTimeInterval(300))
        }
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
            replacement = Self.allModels().first {
                Self.bundleIdentifier(of: $0)?.lowercased()
                    == current.bundleIdentifier.lowercased()
            }
        } else {
            replacement = Self.allModels().first {
                Self.relativeBundlePath(of: $0) == current.expectedPath
            }
        }
        if let replacement, replacement !== current.model {
            let shouldReturn = !current.userSwitchedTab
            armed = nil
            stopPolling()
            if shouldReturn { selectTab("sourcesplus") }
            finishCover()
            Task {
                await AppState.shared.load()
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
            ringView.widthAnchor.constraint(equalToConstant: 44),
            ringView.heightAnchor.constraint(equalToConstant: 44),
        ])
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(
            arcCenter: CGPoint(x: 22, y: 22), radius: 20,
            startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.systemBlue.cgColor
        ring.lineWidth = 3
        ring.lineCap = .round
        ring.lineDashPattern = [4, 5]
        ringView.layer.addSublayer(ring)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = Double.pi * 2
        spin.duration = 1.4
        spin.repeatCount = .infinity
        ring.add(spin, forKey: "spin")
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
        coverStatus = status
        window.rootViewController = vc
        window.isHidden = false
        coverWindow = window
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
            ring.removeAnimation(forKey: "spin")
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.3)
            ring.lineDashPattern = nil
            ring.strokeColor = UIColor.systemGreen.cgColor
            CATransaction.commit()
            let tick = CAShapeLayer()
            let tickPath = UIBezierPath()
            tickPath.move(to: CGPoint(x: 13, y: 22.5))
            tickPath.addLine(to: CGPoint(x: 19.5, y: 29))
            tickPath.addLine(to: CGPoint(x: 31, y: 15.5))
            tick.path = tickPath.cgPath
            tick.fillColor = UIColor.clear.cgColor
            tick.strokeColor = UIColor.systemGreen.cgColor
            tick.lineWidth = 3.5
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
            replacement = Self.allModels().first {
                Self.bundleIdentifier(of: $0)?.lowercased()
                    == current.bundleIdentifier.lowercased()
            }
        } else {
            replacement = Self.allModels().first {
                Self.relativeBundlePath(of: $0) == current.expectedPath
            }
        }
        if let replacement, replacement !== current.model {
            let shouldReturn = !current.userSwitchedTab
            armed = nil
            stopPolling()
            if shouldReturn { selectTab("sourcesplus") }
            finishCover()
            Task {
                await AppState.shared.load()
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
            ringView.widthAnchor.constraint(equalToConstant: 44),
            ringView.heightAnchor.constraint(equalToConstant: 44),
        ])
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(
            arcCenter: CGPoint(x: 22, y: 22), radius: 20,
            startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.systemBlue.cgColor
        ring.lineWidth = 3
        ring.lineCap = .round
        ring.lineDashPattern = [4, 5]
        ringView.layer.addSublayer(ring)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = Double.pi * 2
        spin.duration = 1.4
        spin.repeatCount = .infinity
        ring.add(spin, forKey: "spin")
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
        coverStatus = status
        window.rootViewController = vc
        window.isHidden = false
        coverWindow = window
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
        let stack = coverStack
        let spinner = coverRing
        let status = coverStatus
        coverStack = nil
        coverRing = nil
        coverStatus = nil
        status?.text = L10n.t("安装完成", "Installed")
        if let stack, let spinner {
            let check = UIView()
            check.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                check.widthAnchor.constraint(equalToConstant: 44),
                check.heightAnchor.constraint(equalToConstant: 44),
            ])
            let circle = CAShapeLayer()
            circle.path = UIBezierPath(
                arcCenter: CGPoint(x: 22, y: 22), radius: 20,
                startAngle: -.pi / 2, endAngle: .pi * 1.5,
                clockwise: true).cgPath
            circle.fillColor = UIColor.clear.cgColor
            circle.strokeColor = UIColor.systemGreen.cgColor
            circle.lineWidth = 3
            circle.lineCap = .round
            circle.strokeEnd = 0
            let tick = CAShapeLayer()
            let tickPath = UIBezierPath()
            tickPath.move(to: CGPoint(x: 13, y: 22.5))
            tickPath.addLine(to: CGPoint(x: 19.5, y: 29))
            tickPath.addLine(to: CGPoint(x: 31, y: 15.5))
            tick.path = tickPath.cgPath
            tick.fillColor = UIColor.clear.cgColor
            tick.strokeColor = UIColor.systemGreen.cgColor
            tick.lineWidth = 3.5
            tick.lineCap = .round
            tick.lineJoin = .round
            tick.strokeEnd = 0
            check.layer.addSublayer(circle)
            check.layer.addSublayer(tick)
            spinner.stopAnimating()
            stack.removeArrangedSubview(spinner)
            spinner.removeFromSuperview()
            stack.addArrangedSubview(check)
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = 0.35
            draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
            draw.fillMode = .forwards
            draw.isRemovedOnCompletion = false
            circle.add(draw, forKey: "draw")
            let tickDraw = CABasicAnimation(keyPath: "strokeEnd")
            tickDraw.fromValue = 0
            tickDraw.toValue = 1
            tickDraw.duration = 0.25
            tickDraw.beginTime = CACurrentMediaTime() + 0.2
            tickDraw.timingFunction = CAMediaTimingFunction(name: .easeOut)
            tickDraw.fillMode = .both
            tickDraw.isRemovedOnCompletion = false
            tick.add(tickDraw, forKey: "draw")
            check.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            UIView.animate(withDuration: 0.45, delay: 0,
                           usingSpringWithDamping: 0.55,
                           initialSpringVelocity: 0.8) {
                check.transform = .identity
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            UIView.animate(withDuration: 0.25, animations: {
                window.alpha = 0
            }, completion: { _ in
                window.isHidden = true
            })
        }
    }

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
