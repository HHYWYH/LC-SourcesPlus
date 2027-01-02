## 源+ v2.1.2（预发布）

源+ 是基于最新 Add-on 版 LiveContainer 的独立源管理插件：AltStore 源浏览、更新提醒、一键安装与插件目录。

- 新增隐藏软件，可在高级选项恢复。
- 新增安装来源记录与换源二次确认，避免修改版被原版静默覆盖。
- Star 数按仓库显示，界面效果优化。
- 修复：滑动误触静默安装；安全模式误触发；聚合提示与忽略角标残留。
- 一键导入插件（实验，默认关闭，开启需同意风险说明）。**风险提示**：插件运行在 LiveContainer 宿主进程内，拥有与宿主相同的权限，恶意或有缺陷的插件可能导致崩溃、数据损坏或隐私泄露。导入前请自行核查插件来源与作者，是否导入由你自行判断，风险自负。Star 数与插件排序仅为公开数据的排布，不代表任何推荐，也不构成安全性保证。

安装：把 `LCSourcesPlus.dylib` 放进 `Documents/Tweaks/UIAddOns/` 并 Sign，重启 LiveContainer。从旧版升级请删掉旧的 `LCSourcesPlugin.dylib`。

## 版本要求

- 本版需要**支持 Add-on 的最新 LiveContainer nightly**（2026-12-26 之后、带 Add-ons 管理与可编辑标签栏的构建）。稳定版和旧 nightly 没有 Add-on 系统，装了也不会出现「源+」标签页。
- 如果你还在用旧版 LiveContainer，请继续使用 [源浏览器 v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0)，功能完整，不要升级到 2.1。

---

## Sources+ v2.1.2 (Prerelease)

Sources+ is a standalone source-management plugin for the latest Add-on LiveContainer: AltStore source browsing, update reminders, one-tap install and a plugin catalog.

- Hide apps, restorable in Advanced Options.
- Install-origin tracking and switch-source confirmation, so modified builds are not silently overwritten by originals.
- Stars shown by repository; UI polish.
- Fixed: swipe accidentally triggering silent install; safe mode false trigger; aggregate hints and ignored badge residue.
- One-tap plugin import (Experimental, off by default, requires agreeing to the risk notice). **Risk notice**: plugins run inside the LiveContainer host process with the same privileges as the host; a malicious or defective plugin may cause crashes, data damage or privacy leaks. Check the plugin's source and author yourself before importing; whether to import is your own decision, at your own risk. Star counts and plugin ordering are merely an arrangement of public data; they do not represent any recommendation or guarantee of safety.

Install: place `LCSourcesPlus.dylib` in `Documents/Tweaks/UIAddOns/`, Sign it, restart LiveContainer. Upgrading from the old version: delete the old `LCSourcesPlugin.dylib`.

## Requirements

- Requires the **latest LiveContainer nightly with Add-on support** (builds after 2026-12-26 with Add-ons management and editable tab bar). Stable and older nightlies have no Add-on system; the Sources+ tab will not appear.
- On older LiveContainer, keep using [Source Browser v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0) instead of upgrading to 2.1.
