import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DownloadProgressRing: View {
    let fraction: Double
    var color: Color = Color(red: 0.145, green: 0.569, blue: 1)
    var size: CGFloat = 32
    @State private var spinAngle = 0.0

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.2), lineWidth: 3)
            Circle()
                .trim(from: 0,
                      to: fraction > 0
                          ? min(max(fraction, 0.02), 1) : 0.25)
                .stroke(color, style: StrokeStyle(
                    lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(fraction > 0 ? -90 : spinAngle))
                .animation(.linear(duration: 0.2), value: fraction)
            if fraction > 0 {
                Text("\(Int(fraction * 100))")
                    .font(.system(size: size * 0.32, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(.linear(duration: 1)
                .repeatForever(autoreverses: false)) {
                spinAngle = 360
            }
        }
        .accessibilityLabel(fraction > 0
            ? L10n.t("下载中 \(Int(fraction * 100))%，点按取消",
                     "Downloading \(Int(fraction * 100))%, tap to cancel")
            : L10n.t("下载中，点按取消", "Downloading, tap to cancel"))
    }
}

struct AppCard: View, Equatable {
    let entry: AppEntry
    var stars: Int?
    var showNewBadge = true
    var showInstalledVersion = false
    var downloadPhase: DownloadManager.Phase?
    var onOpen: () -> Void
    var onInstall: () -> Void
    @State private var confirming = false

    /// Closures capture the same entry, so entry + download phase
    /// decide: unchanged cards skip re-rendering during
    /// refresh/scroll, progress ticks still re-render their card.
    static func == (lhs: AppCard, rhs: AppCard) -> Bool {
        lhs.entry == rhs.entry && lhs.stars == rhs.stars
            && lhs.downloadPhase == rhs.downloadPhase
            && lhs.showInstalledVersion == rhs.showInstalledVersion
            && lhs.showNewBadge == rhs.showNewBadge
    }

    /// Installed category shows the actual installed version
    /// (with build when it differs); elsewhere the source latest.
    private var displayVersion: String? {
        if showInstalledVersion, let installed = entry.installed,
           let version = installed.version, !version.isEmpty {
            if let build = installed.buildVersion, !build.isEmpty, build != version, build != "0" {
                return "\(version) (\(build))"
            }
            return version
        }
        return entry.latestVersion?.version
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                AppIcon(url: entry.iconURL, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.app.name)
                            .font(.headline)
                            .lineLimit(1)
                        if entry.isFavorite {
                            Image(systemName: "bookmark.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                        }
                        if showNewBadge && entry.showsNewBadge {
                            Text(L10n.t("新", "New"))
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.red, in: Capsule())
                        }
                    }
                    if let developer = entry.app.developerName, !developer.isEmpty {
                        Text(developer)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    if let version = displayVersion {
                        Text("v\(version)")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
            }

            if let description = entry.shortDescription {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if entry.updateIgnored, let update = entry.rawUpdateInfo {
                Label(L10n.t("已忽略 \(update.latestVersion) 更新", "Ignored \(update.latestVersion)"),
                      systemImage: "bell.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            } else if let update = entry.updateInfo {
                Label(entry.originMatch == .other
                      ? L10n.t("可更新 \(update.installedVersion) → \(update.latestVersion) · 来源 \(entry.sourceName)", "Update \(update.installedVersion) → \(update.latestVersion) · from \(entry.sourceName)")
                      : L10n.t("可更新 \(update.installedVersion) → \(update.latestVersion)", "Update \(update.installedVersion) → \(update.latestVersion)"),
                      systemImage: "arrow.up.circle.fill")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.15), in: Capsule())
            }

            HStack(alignment: .center, spacing: 8) {
                metaLine
                Spacer(minLength: 8)
                installButton
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture { onOpen() }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 20)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .fill(LinearGradient(
                        colors: [tintColor.opacity(0.07), Color.clear],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 2)
    }

    private var tintColor: Color {
        entry.updateInfo != nil ? .orange : Color(red: 0.145, green: 0.569, blue: 1)
    }

    private var metaLine: some View {
        HStack(spacing: 4) {
            if entry.showsSourceName {
                Text(entry.sourceName)
                    .foregroundStyle(.secondary)
                if !entry.metaText.isEmpty {
                    Text("·").foregroundStyle(.secondary)
                }
            }
            if !entry.metaText.isEmpty {
                Text(entry.metaText)
                    .foregroundStyle(.secondary)
            }
            if let stars {
                if !entry.metaText.isEmpty {
                    Text("·").foregroundStyle(.secondary)
                }
                HStack(spacing: 2) {
                    Text(RepoStars.format(stars))
                        .foregroundStyle(.secondary)
                    Image(systemName: "star.fill")
                        .foregroundStyle(RepoStars.starColor)
                }
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    /// Known different source: first tap arms confirmation on
    /// the button itself, second tap within 3s overwrites.
    private var needsConfirm: Bool {
        AppDefaults.store.bool(forKey: "SilentInstallEnabled")
            && entry.isInstalled && entry.originMatch == .other
            && entry.updateInfo != nil && downloadPhase == nil
    }

    private func tapInstall() {
        if needsConfirm && !confirming {
            confirming = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                confirming = false
            }
        } else {
            confirming = false
            onInstall()
        }
    }

    private var installButton: some View {
        Button(action: tapInstall) {
            if case .downloading(let fraction) = downloadPhase {
                HStack(spacing: 6) {
                    DownloadProgressRing(fraction: fraction, size: 28)
                    Text(L10n.t("取消", "Cancel"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(installButtonForeground)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .background(installButtonBackground, in: Capsule())
            } else {
                Text(installButtonTitle)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(installButtonForeground)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(installButtonBackground, in: Capsule())
            }
        }
        .buttonStyle(.plain)
    }

    private var installButtonTitle: String {
        switch downloadPhase {
        case .downloading:
            // Ring button handles this state; title unused.
            return L10n.t("取消", "Cancel")
        case .ready:
            return L10n.t("安装", "Install")
        case .failed:
            return L10n.t("重试", "Retry")
        case nil:
            break
        }
        if needsConfirm {
            return confirming
                ? L10n.t("确认覆盖？", "Overwrite?")
                : L10n.t("换源更新", "Switch & Update")
        }
        if entry.updateInfo != nil { return L10n.t("更新", "Update") }
        if entry.isInstalled { return L10n.t("已安装", "Installed") }
        return entry.downloadURL == nil ? L10n.t("详情", "Details") : L10n.t("+ 安装", "+ Install")
    }

    private var installButtonBackground: Color {
        if downloadPhase != nil { return Color(red: 0.145, green: 0.569, blue: 1).opacity(0.14) }
        if entry.updateInfo != nil { return Color.orange.opacity(0.18) }
        if entry.isInstalled { return Color.secondary.opacity(0.12) }
        return Color(red: 0.145, green: 0.569, blue: 1).opacity(0.14)
    }

    private var installButtonForeground: Color {
        if downloadPhase != nil { return Color(red: 0.145, green: 0.569, blue: 1) }
        if entry.updateInfo != nil { return .orange }
        if entry.isInstalled { return .secondary }
        return Color(red: 0.145, green: 0.569, blue: 1)
    }
}

struct AppIcon: View {
    let url: URL?
    var size: CGFloat = 48

    var body: some View {
        CachedAsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "app")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.22)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

