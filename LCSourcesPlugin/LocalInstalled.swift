import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Local-only installed apps (not in any source)

enum LocalAppIcon {
    private static let cache = NSCache<NSString, UIImage>()
    static func image(bundlePath: String) -> UIImage? {
        if let hit = cache.object(forKey: bundlePath as NSString) { return hit }
        guard !bundlePath.isEmpty,
              let plist = NSDictionary(contentsOfFile: bundlePath + "/Info.plist")
        else { return nil }
        var names: [String] = []
        if let icons = plist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            names = files
        }
        if names.isEmpty, let file = plist["CFBundleIconFile"] as? String {
            names = [file]
        }
        // Prefer the largest variant present on disk.
        var best: UIImage?
        var bestArea: CGFloat = 0
        for name in names {
            for suffix in ["@3x.png", "@2x.png", ".png", ""] {
                let path = bundlePath + "/" + name + suffix
                if let image = UIImage(contentsOfFile: path) {
                    let area = image.size.width * image.size.height
                    if area > bestArea { best = image; bestArea = area }
                    break
                }
            }
        }
        if let best { cache.setObject(best, forKey: bundlePath as NSString) }
        return best
    }
}

struct LocalAppIconView: View {
    let app: InstalledApp
    var size: CGFloat = 64
    var body: some View {
        Group {
            if let image = LocalAppIcon.image(bundlePath: app.bundlePath) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "app").font(.title3).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .overlay(RoundedRectangle(cornerRadius: size * 0.22)
            .stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

struct LocalInstalledCard: View {
    let app: InstalledApp
    var onOpen: () -> Void
    private var versionText: String? {
        guard let version = app.version, !version.isEmpty else { return nil }
        if let build = app.buildVersion, !build.isEmpty, build != version, build != "0" {
            return "v\(version) (\(build))"
        }
        return "v\(version)"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                LocalAppIconView(app: app, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.headline).lineLimit(1)
                    Text(app.bundleIdentifier)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let versionText {
                    Text(versionText)
                        .font(.caption).fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }
            Text(L10n.t("本地安装 · 未在源中", "Local install · Not in sources"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(RoundedRectangle(cornerRadius: 20)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 2))
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture { onOpen() }
    }
}

struct LocalInstalledDetailView: View {
    let app: InstalledApp
    @State private var bundleSize: String?
    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    LocalAppIconView(app: app, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name).font(.title3).fontWeight(.semibold)
                        Text(L10n.t("本地安装 · 未在源中", "Local install · Not in sources"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                row(L10n.t("Bundle ID", "Bundle ID"), app.bundleIdentifier)
                if let version = app.version, !version.isEmpty {
                    row(L10n.t("版本", "Version"), version)
                }
                if let build = app.buildVersion, !build.isEmpty {
                    row(L10n.t("构建号", "Build"), build)
                }
                if let bundleSize {
                    row(L10n.t("应用包大小", "Bundle Size"), bundleSize)
                }
                if !app.bundlePath.isEmpty {
                    row(L10n.t("安装路径", "Bundle Path"), app.bundlePath)
                }
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let path = app.bundlePath
            bundleSize = await Task.detached(priority: .utility) {
                Self.formattedBundleSize(path: path)
            }.value
        }
    }
    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent { Text(value).multilineTextAlignment(.trailing) } label: { Text(title) }
    }
    private nonisolated static func formattedBundleSize(path: String) -> String? {
        guard !path.isEmpty,
              let enumerator = FileManager.default.enumerator(atPath: path)
        else { return nil }
        var total: Int64 = 0
        for case let file as String in enumerator {
            let attrs = try? FileManager.default.attributesOfItem(
                atPath: path + "/" + file)
            total += (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard total > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
