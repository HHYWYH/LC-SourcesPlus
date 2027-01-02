import SwiftUI
import UIKit

struct PluginCard: View {
    @ObservedObject private var repoStars = RepoStars.shared
    let plugin: CatalogPlugin
    let state: PluginInstallState
    var hasUpdate = false
    var updateIgnored = false
    var installedVersion: String?
    var showStars = false
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                PluginDefaultIcon()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(plugin.name)
                            .font(.headline)
                            .lineLimit(1)
                        if plugin.selfMade {
                            Text(L10n.t("作者自制", "By the author"))
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(red: 0.145, green: 0.569,
                                                  blue: 1),
                                            in: Capsule())
                        }
                    }
                    Text(plugin.author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    Text("v\(plugin.approvedVersion)")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12),
                                    in: Capsule())
                }
                .onAppear { repoStars.request(plugin.repo) }
            }
            if let description = plugin.localizedDescription {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // IPA-style update capsule (AppCard): orange when an
            // update is available, grey when ignored.
            if updateIgnored {
                Label(L10n.t("已忽略 v\(plugin.approvedVersionText) 更新",
                             "Ignored v\(plugin.approvedVersionText)"),
                      systemImage: "bell.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12),
                                in: Capsule())
            } else if hasUpdate {
                Label(updateLabelText,
                      systemImage: "arrow.up.circle.fill")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.15),
                                in: Capsule())
            }
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 4) {
                    Text(plugin.placementLabel)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(red: 0.145, green: 0.569,
                                               blue: 1))
                    if plugin.status == "display-only" {
                        Text("· " + L10n.t("只展示", "Display only"))
                            .foregroundStyle(.secondary)
                    }
                    if let count = plugin.stars
                        ?? repoStars.stars[plugin.repo] {
                        Text("·").foregroundStyle(.secondary)
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(RepoStars.starColor)
                            Text(RepoStars.format(count))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.caption)
                .lineLimit(1)
                Spacer(minLength: 8)
                Text(hasUpdate
                     ? L10n.t("更新", "Update") : state.label)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(hasUpdate ? Color.orange
                        : state == .notInstalled
                        ? Color(red: 0.145, green: 0.569, blue: 1)
                        : Color.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(hasUpdate
                        ? Color.orange.opacity(0.18)
                        : Color.secondary.opacity(0.12),
                                in: Capsule())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onTapGesture { onOpen() }
    }

    private var updateLabelText: String {
        if let installedVersion {
            return L10n.t(
                "可更新 \(installedVersion) → \(plugin.approvedVersionText)",
                "Update \(installedVersion) → \(plugin.approvedVersionText)")
        }
        return L10n.t("可更新 · 本地版本未知",
                      "Update available · local version unknown")
    }

    // Same gradient tint as AppCard: orange with an update,
    // blue otherwise.
    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 20)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .fill(LinearGradient(
                        colors: [tintColor.opacity(0.07), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing)))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.04),
                    radius: 8, x: 0, y: 2)
    }

    private var tintColor: Color {
        hasUpdate ? .orange : Color(red: 0.145, green: 0.569, blue: 1)
    }
}

