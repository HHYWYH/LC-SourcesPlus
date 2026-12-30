## 源+ v2.0.0 build 79（预发布）

- 改名源+ / Sources+，转为基于最新 Add-on 版 LiveContainer 的独立插件，只提供 dylib，不再兼容旧版 LiveContainer。
- 自行管理源列表（添加/删除/启用停用），首次启动自动导入原生源列表，之后不再同步；管理源页可一键从 LC 原生源导入补齐。
- 已安装与更新检测改走官方 Add-on 通道，标签角标走官方 API，冷启动即显示；已安装卡片显示实际安装版本号。
- 源里 Bundle ID 写错的应用会自动学习别名映射，安装后也能正确识别已安装、更新与历史记录。
- 新增高级选项：静默安装（实验），覆盖更新自动替换、装完跳回源+，默认关闭；安装时显示模糊遮罩与圆环动画，全程不跳页；完成检测更宽容，遮罩 90 秒超时自动移除。
- 详情页改为导航推入，可直接在详情页更新；首次安装后按钮状态切换更快。
- 历史重装可取消，队列显示蓝色进度条；历史卡片不再显示 New 标志；备份文件名改为 `sources-plus-backup.json`。
- 收藏为空时隐藏收藏标签，空白页整页可左右滑动切换分类。
- 界面蓝色统一，遮罩圆环改为 13 段虚线环 + 内环渐变（头亮尾透），完成显示绿色对勾；菜单底部显示版本号。
- 英文界面标签缩短（Sources / Recent），不再截断。
- 图片缓存与源数据隔离，不再影响整个 LiveContainer。

安装：把 `LCSourcesPlus.dylib` 放进 `Documents/Tweaks/UIAddOns/` 并 Sign，重启 LiveContainer。从旧版升级请删掉旧的 `LCSourcesPlugin.dylib`。

## 版本要求

- 本版需要**支持 Add-on 的最新 LiveContainer nightly**（2026-12-26 之后、带 Add-ons 管理与可编辑标签栏的构建）。稳定版和旧 nightly 没有 Add-on 系统，装了也不会出现「源+」标签页。
- 如果你还在用旧版 LiveContainer，请继续使用 [源浏览器 v1.17.0](https://github.com/HHYWYH/LC-SourcesPlus/releases/tag/v1.17.0)，功能完整，不要升级到 2.0。
