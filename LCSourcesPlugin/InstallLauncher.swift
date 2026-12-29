import Foundation
import UIKit

/// Invokes LiveContainer's install flow via
/// `livecontainer://install?url=<percent-encoded downloadURL>`.
/// Runs in the primary LiveContainer host process (add-on tab);
/// DownloadManager hands it a local file URL after downloading.
enum InstallLauncher {
    /// The only scheme that can install/manage apps.
    static let primaryScheme = "livecontainer"

    /// Explanation shown in install-failure alerts.
    static var guidanceText: String {
        L10n.t("源+ 运行在 LiveContainer 内，点「安装/更新」会直接调起 LiveContainer 的安装流程。若调起失败，请确认 LiveContainer 为支持 Add-on 的最新 nightly，并重试。",
               "Sources+ runs inside LiveContainer; tapping Install/Update starts LiveContainer's install flow directly. If that fails, make sure LiveContainer is a recent Add-on-capable nightly and try again.")
    }

    /// Opens the primary LiveContainer install deep link; calls `onFailure`
    /// on the main queue if it could not be opened.
    static func launch(downloadURL: URL, onFailure: @escaping () -> Void) {
        var components = URLComponents()
        components.scheme = primaryScheme
        components.host = "install"
        components.queryItems = [URLQueryItem(name: "url", value: downloadURL.absoluteString)]
        guard let url = components.url else {
            DispatchQueue.main.async { onFailure() }
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            if !success {
                DispatchQueue.main.async { onFailure() }
            }
        }
    }
}
