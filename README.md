<h1 align="center">源+ / Sources+</h1>

<p align="center">
  LiveContainer 官方 Add-on 独立源管理插件<br>
  卡片列表 · 分类筛选 · 截图详情 · 已安装更新提醒
</p>

<p align="center">
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/releases"><img src="https://img.shields.io/github/v/release/HHYWYH/LC-SourcesPlus?include_prereleases&style=flat-square" alt="Release"></a>
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/releases"><img src="https://img.shields.io/github/downloads/HHYWYH/LC-SourcesPlus/total?style=flat-square" alt="Downloads"></a>
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/stargazers"><img src="https://img.shields.io/github/stars/HHYWYH/LC-SourcesPlus?style=flat-square" alt="Stars"></a>
</p>

<p align="center">
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/releases"><strong>下载最新版</strong></a>
  · 界面语言跟随系统（中文 / English）
</p>

<p align="center">
  中文 | <a href="README.en.md">English</a>
</p>

> **2.0 起为独立插件**：基于最新 Add-on 版 LiveContainer（nightly），只提供 dylib，不再兼容旧版 LiveContainer，不再提供 IPA。插件自行管理源列表，不与 LiveContainer 原生源页同步。

<table align="center">
  <tr>
    <td align="center"><img src="docs/screenshots/list.jpeg" width="220" alt="源+ 列表"></td>
    <td align="center"><img src="docs/screenshots/menu.jpeg?v=2" width="220" alt="源+ 菜单"></td>
    <td align="center"><img src="docs/screenshots/silent-install.jpeg" width="220" alt="静默安装（实验）"></td>
  </tr>
  <tr>
    <td align="center"><sub>应用列表：更新提醒与下载进度</sub></td>
    <td align="center"><sub>菜单：管理源、历史记录、高级选项</sub></td>
    <td align="center"><sub>高级选项：静默安装（实验）</sub></td>
  </tr>
</table>

## 安装

1. 使用支持 Add-on 的最新 LiveContainer nightly。
2. 从 [Releases](https://github.com/HHYWYH/LC-SourcesPlus/releases) 下载 `LCSourcesPlus.dylib`。
3. 把 dylib 放进 LiveContainer 的 `Documents/Tweaks/UIAddOns/`，在 LiveContainer 里对它执行 **Sign**（必须签名，未签名无法加载）。
4. 重启 LiveContainer，底部出现「源+」标签页即成功；更新角标会显示在标签上。
5. 从旧版源浏览器升级：删掉旧的 `LCSourcesPlugin.dylib`，源列表与历史数据会自动迁移。

## 功能

- 独立管理源：添加、删除、启用/停用都在「管理源」里完成；首次启动自动导入 LiveContainer 原生源列表，之后互不影响。
- 浏览全部源中的 App，支持搜索、按源与分类筛选、排序和「仅看可更新」；左右滑动循环切换分类（已安装 / 收藏 / 全部 / 各分类）。
- App 详情：截图、简介、最新版发布说明、版本历史（各版本说明可展开）、已安装状态。
- 已安装与更新检测走 LiveContainer 官方 Add-on 通道；可更新时标签显示角标，支持收藏、忽略指定版本、一键忽略全部更新 / 清除全部忽略。
- 自下载安装：点安装/更新后在当前页下载，按钮显示环形进度、点按可取消，下载完交 LiveContainer 官方安装流程。
- 静默安装（实验）：高级选项里开启后，覆盖更新自动选择「替换现有应用」，装完自动跳回源+。默认关闭，开启前有风险提示。
- 历史记录：历史源与历史安装记录，可导出/导入备份，一键添加全部历史源、逐个排队重装（蓝色进度条，可取消）。
- 界面语言跟随系统（中文 / English）。

## 说明

- 只在主 LiveContainer 里注册标签页。
- 静默安装为实验功能：LiveContainer 会先删除旧版本再移入新包签名，签名失败时旧版本无法回滚，仅建议配合可信源使用。
