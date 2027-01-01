## 源+ v2.1.0 build 4（预发布）

源+ 是基于最新 Add-on 版 LiveContainer 的独立源管理插件：自管源列表、官方通道已安装/更新检测与角标、详情与版本历史、静默安装（实验）、历史备份与重装。

- 新增插件目录：插件标签页收录 LiveContainer 插件条目，含详情、发布说明与更新提醒（插件更新橙点/橙色角标，与 IPA 红色区分）；忽略更新与 IPA 共用菜单一键忽略/取消，详情页可单个忽略。管理源页可停用插件源，停用后插件标签隐藏。
- 一键导入插件（实验，默认关闭，开启需同意风险说明）：目录内 UIAddOns 插件可直接下载、校验并导入，旧式安装插件只展示并跳转 Release；支持卸载与数据文件夹清理选择。**风险提示**：插件运行在 LiveContainer 宿主进程内，拥有与宿主相同的权限，恶意或有缺陷的插件可能导致崩溃、数据损坏或隐私泄露。导入前请自行核查插件来源与作者，是否导入由你自行判断，风险自负。
- 新增 Star 显示与按 Star 数排序（插件与 IPA 卡片/详情，版本号下方黄色星标）；源 JSON 带 `stars`/`repoURL` 字段时优先读取。可更新项无视排序置顶。Star 数与排序仅为公开数据的排布，不代表任何推荐，也不构成安全性保证。

安装：把 `LCSourcesPlus.dylib` 放进 `Documents/Tweaks/UIAddOns/` 并 Sign，重启 LiveContainer。从旧版升级请删掉旧的 `LCSourcesPlugin.dylib`。

## 版本要求

- 本版需要**支持 Add-on 的最新 LiveContainer nightly**（2026-12-26 之后、带 Add-ons 管理与可编辑标签栏的构建）。稳定版和旧 nightly 没有 Add-on 系统，装了也不会出现「源+」标签页。
- 如果你还在用旧版 LiveContainer，请继续使用 [源浏览器 v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0)，功能完整，不要升级到 2.1。

---

## Sources+ v2.1.0 build 4 (Prerelease)

Sources+ is a standalone source-management plugin for the latest Add-on LiveContainer: self-managed source list, official-channel installed/update detection and badge, details with version history, Silent Install (Experimental), history backup and reinstall.

- New plugin catalog: a Plugins tab listing LiveContainer plugin entries with details, release notes and update reminders (orange dot/badge for plugin updates, distinct from red for IPAs); ignore-update shares the menu-wide ignore/clear with IPAs, with per-plugin ignore in details. The plugin source can be disabled in Manage Sources, hiding the Plugins tab.
- One-tap plugin import (Experimental, off by default, requires agreeing to the risk notice): UIAddOns plugins in the catalog can be downloaded, verified and imported directly; legacy-install plugins are display-only with a Release link. Uninstall with optional data-folder cleanup. **Risk notice**: plugins run inside the LiveContainer host process with the same privileges as the host; a malicious or defective plugin may cause crashes, data damage or privacy leaks. Check the plugin's source and author yourself before importing; whether to import is your own decision, at your own risk.
- GitHub stars shown on plugin and IPA cards/details (yellow star under the version) with sort-by-stars; source JSON `stars`/`repoURL` fields are read first when present. Items with updates are pinned above sorting. Star counts and ordering are merely an arrangement of public data; they do not represent any recommendation or guarantee of safety.

Install: place `LCSourcesPlus.dylib` in `Documents/Tweaks/UIAddOns/`, Sign it, restart LiveContainer. Upgrading from the old version: delete the old `LCSourcesPlugin.dylib`.

## Requirements

- Requires the **latest LiveContainer nightly with Add-on support** (builds after 2026-12-26 with Add-ons management and editable tab bar). Stable and older nightlies have no Add-on system; the Sources+ tab will not appear.
- On older LiveContainer, keep using [Source Browser v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0) instead of upgrading to 2.1.
