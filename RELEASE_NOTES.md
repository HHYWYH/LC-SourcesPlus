## 源+ v2.0.0 build 86（预发布）

源+ 是基于最新 Add-on 版 LiveContainer 的独立源管理插件：自管源列表、官方通道已安装/更新检测与角标、详情与版本历史、静默安装（实验）、历史备份与重装。

- 新增：无源时也可查看已安装应用（本地卡片 + 简版详情，含实际版本/构建号/包大小）；管理源可一键从 LC 原生源导入；已安装卡片显示实际安装版本号；源里 Bundle ID 写错的应用自动学习别名映射；导入备份后自动添加全部历史源，导入结果改轻量提示。
- 修复：静默新装在有隐藏应用时可能记错 Bundle ID；重装/降级时安装包可能被提前清理；滑动切换分类有残影。静默安装遮罩超时延长，8 秒后点按可隐藏，装完仍自动跳回。

安装：把 `LCSourcesPlus.dylib` 放进 `Documents/Tweaks/UIAddOns/` 并 Sign，重启 LiveContainer。从旧版升级请删掉旧的 `LCSourcesPlugin.dylib`。

## 版本要求

- 本版需要**支持 Add-on 的最新 LiveContainer nightly**（2026-12-26 之后、带 Add-ons 管理与可编辑标签栏的构建）。稳定版和旧 nightly 没有 Add-on 系统，装了也不会出现「源+」标签页。
- 如果你还在用旧版 LiveContainer，请继续使用 [源浏览器 v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0)，功能完整，不要升级到 2.0。

---

## Sources+ v2.0.0 build 86 (Prerelease)

Sources+ is a standalone source-management plugin for the latest Add-on LiveContainer: self-managed source list, official-channel installed/update detection and badge, details with version history, Silent Install (Experimental), history backup and reinstall.

- New: view installed apps even with no sources (local cards + simple detail with actual version/build/size); one-tap import from LiveContainer sources in Manage Sources; installed cards show the actual installed version; wrong source Bundle IDs are auto-matched via learned alias mapping; backup import auto-adds all history sources with a lightweight toast.
- Fixed: silent new installs could learn the wrong Bundle ID when hidden apps exist; reinstall/downgrade packages could be cleared early; ghosting when swiping between categories. Silent-install cover timeout extended; tap to hide after 8s, still auto-returns when done.

Install: place `LCSourcesPlus.dylib` in `Documents/Tweaks/UIAddOns/`, Sign it, restart LiveContainer. Upgrading from the old version: delete the old `LCSourcesPlugin.dylib`.

## Requirements

- Requires the **latest LiveContainer nightly with Add-on support** (builds after 2026-12-26 with Add-ons management and editable tab bar). Stable and older nightlies have no Add-on system; the Sources+ tab will not appear.
- On older LiveContainer, keep using [Source Browser v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0) instead of upgrading to 2.0.
