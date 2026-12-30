## 源+ v2.0.0 build 83（预发布）

- 改名源+ / Sources+，转为基于最新 Add-on 版 LiveContainer 的独立插件，只提供 dylib，不再兼容旧版 LiveContainer。
- 自行管理源列表（添加/删除/启用停用），首次启动自动导入原生源列表，之后不再同步；管理源页可一键从 LC 原生源导入补齐。
- 已安装与更新检测改走官方 Add-on 通道，标签角标走官方 API，冷启动即显示；已安装卡片显示实际安装版本号。
- 源里 Bundle ID 写错的应用会自动学习别名映射，安装后也能正确识别已安装、更新与历史记录。
- 新增高级选项：静默安装（实验），覆盖更新自动替换、装完跳回源+，默认关闭；安装全程不跳页。
- 静默安装更安全：新装只认唯一新增应用学习别名，有隐藏应用时不再记错 Bundle ID；重装/降级的安装包不再被提前清理；遮罩超时延长，8 秒后可点按隐藏，装完仍自动跳回。
- 左右滑动切换分类改为瞬间切换，不再有淡化残影。
- 未添加源时也能查看已安装应用：本地卡片显示图标与实际版本，可点开简版详情（版本/构建号/大小/路径）。
- 详情页改为导航推入，可直接在详情页更新；首次安装后按钮状态切换更快。
- 历史重装可取消，队列显示蓝色进度条；历史卡片不再显示 New 标志；备份文件名改为 `sources-plus-backup.json`。
- 收藏为空时隐藏收藏标签，空白页整页可左右滑动切换分类。
- 界面蓝色统一；菜单底部显示版本号。
- 英文界面标签缩短（Sources / Recent），不再截断。
- 图片缓存与源数据隔离，不再影响整个 LiveContainer。

安装：把 `LCSourcesPlus.dylib` 放进 `Documents/Tweaks/UIAddOns/` 并 Sign，重启 LiveContainer。从旧版升级请删掉旧的 `LCSourcesPlugin.dylib`。

## 版本要求

- 本版需要**支持 Add-on 的最新 LiveContainer nightly**（2026-12-26 之后、带 Add-ons 管理与可编辑标签栏的构建）。稳定版和旧 nightly 没有 Add-on 系统，装了也不会出现「源+」标签页。
- 如果你还在用旧版 LiveContainer，请继续使用 [源浏览器 v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0)，功能完整，不要升级到 2.0。

---

## Sources+ v2.0.0 build 83 (Prerelease)

- Renamed to Sources+ / 源+, now a standalone plugin for the latest Add-on LiveContainer, dylib only, no longer compatible with older LiveContainer.
- Manages its own source list (add / remove / enable-disable); imports your native sources once on first launch, no ongoing sync. Manage Sources can import from LiveContainer sources anytime to fill in missing ones.
- Installed/update detection via the official Add-on channel; tab badge via the official API, shown on cold start. Installed cards show the actual installed version.
- Apps whose source Bundle ID is wrong are auto-matched via learned alias mapping, so installed state, updates and history stay correct.
- New Advanced option: Silent Install (Experimental) — overwrite updates auto-replace and return to Sources+, off by default, no page jumps during install.
- Safer silent install: new installs only learn the alias from the single newly added app, so hidden apps no longer cause wrong Bundle ID matching; reinstall/downgrade packages are no longer cleared early; cover timeout extended, tap to hide after 8 seconds, still auto-returns when done.
- Swipe category switching is now instant, no crossfade ghosting.
- Installed apps are viewable with no sources added: local cards show icon and actual version, with a simple detail page (version / build / size / path).
- Detail page is now a navigation push; update directly from the detail page. Button state switches faster after first install.
- History reinstall can be cancelled, queue shows a blue progress bar; history cards no longer show the New badge; backup file renamed to `sources-plus-backup.json`.
- Favorites tab hides when empty; blank pages swipe across the whole page to switch categories.
- Unified blue accent; version shown at the bottom of the menu.
- Shorter English labels (Sources / Recent), no more truncation.
- Image cache and source data are isolated, no longer affecting all of LiveContainer.

Install: place `LCSourcesPlus.dylib` in `Documents/Tweaks/UIAddOns/`, Sign it, restart LiveContainer. Upgrading from the old version: delete the old `LCSourcesPlugin.dylib`.

## Requirements

- Requires the **latest LiveContainer nightly with Add-on support** (builds after 2026-12-26 with Add-ons management and editable tab bar). Stable and older nightlies have no Add-on system; the Sources+ tab will not appear.
- On older LiveContainer, keep using [Source Browser v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0) instead of upgrading to 2.0.
