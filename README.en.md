<h1 align="center">Sources+ / 源+</h1>

<p align="center">
  An independent source-management add-on for LiveContainer<br>
  Card list · Category filters · Plugin catalog · Update badges
</p>

<p align="center">
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/releases"><img src="https://img.shields.io/github/v/release/HHYWYH/LC-SourcesPlus?include_prereleases&style=flat-square" alt="Release"></a>
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/releases"><img src="https://img.shields.io/github/downloads/HHYWYH/LC-SourcesPlus/total?style=flat-square" alt="Downloads"></a>
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/stargazers"><img src="https://img.shields.io/github/stars/HHYWYH/LC-SourcesPlus?style=flat-square" alt="Stars"></a>
</p>

<p align="center">
  <a href="https://github.com/HHYWYH/LC-SourcesPlus/releases"><strong>Download</strong></a>
  · UI follows system language (English / 中文）
</p>

<p align="center">
  <a href="README.md">中文</a> | English
</p>

> **2.0 is a standalone add-on**: built on the latest Add-on-capable LiveContainer (nightly), dylib only, no longer compatible with older LiveContainer versions, no IPA edition. It manages its own source list, independent of LiveContainer's native Sources page.

<table align="center">
  <tr>
    <td align="center"><img src="docs/screenshots/list.jpeg" width="220" alt="Sources+ list"></td>
    <td align="center"><img src="docs/screenshots/menu.jpeg?v=2" width="220" alt="Sources+ menu"></td>
    <td align="center"><img src="docs/screenshots/silent-install.jpeg" width="220" alt="Silent Install (Experimental)"></td>
  </tr>
  <tr>
    <td align="center"><sub>App list: update hints and download progress</sub></td>
    <td align="center"><sub>Menu: Manage Sources, History, Advanced</sub></td>
    <td align="center"><sub>Advanced: Silent Install (Experimental)</sub></td>
  </tr>
</table>

## Install

1. Use the latest Add-on-capable LiveContainer nightly.
2. Download `LCSourcesPlus.dylib` from [Releases](https://github.com/HHYWYH/LC-SourcesPlus/releases).
3. Put the dylib in LiveContainer's `Documents/Tweaks/UIAddOns/` and **Sign** it in LiveContainer (required; unsigned dylibs will not load).
4. Restart LiveContainer; a **Sources+** tab appears with an update badge.
5. Upgrading from the old Source Browser: delete the old `LCSourcesPlugin.dylib`; sources and history migrate automatically.

## Features

- Independent source management: add, delete, enable/disable in Manage Sources; first launch imports LiveContainer's native source list, then the two lists are independent.
- Browse apps from all sources with search, per-source and category filters, sorting, and "updates only"; swipe to cycle categories (Installed / Plugins / Favorites / All / categories).
- App details: screenshots, description, latest release notes, version history, installed state.
- Installed/update detection via LiveContainer's official add-on channel; tab badge, favorites, ignore a version, ignore all updates / clear all ignores.
- Self-download install: progress ring on the button, tap to cancel, then hands off to LiveContainer's official install flow.
- Silent Install (Experimental): when enabled in Advanced, updates auto-choose Replace and return to Sources+ when done. Off by default, with a risk warning.
- History: past sources and installs, export/import backup, add all history sources, queued reinstall with a blue progress bar and cancel.
- Plugin catalog: a Plugins tab listing LiveContainer plugin entries with details, release notes and update reminders (orange dot/badge for plugin updates, distinct from red for IPAs); ignore-update is shared with IPAs. The plugin source can be disabled in Manage Sources.
- One-tap plugin import (Experimental, off by default, requires agreeing to the risk notice): UIAddOns plugins in the catalog can be downloaded, verified and imported directly; legacy-install plugins are display-only with a Release link. Uninstall with optional data-folder cleanup. **Risk notice**: plugins run inside the LiveContainer host process with the same privileges as the host; a malicious or defective plugin may cause crashes, data damage or privacy leaks. Check the plugin's source and author yourself before importing; whether to import is your own decision, at your own risk.
- GitHub stars and sort-by-stars for plugins and IPAs; source JSON `stars`/`repoURL` fields are read first when present. Items with updates are pinned above sorting. Star counts and ordering are merely an arrangement of public data; they do not represent any recommendation or guarantee of safety.
- UI follows system language (English / 中文）.

## Notes

- Registers its tab only in the primary LiveContainer.
- Silent Install is experimental: LiveContainer deletes the old version before moving and signing the new package, so a signing failure cannot roll back. Use only with trusted sources.

> ⭐ If this plugin helps you, a Star would be much appreciated — it's what keeps me updating and improving it.

## Star History

<a href="https://star-history.com/#HHYWYH/LC-SourcesPlus&Date">
 <picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=HHYWYH/LC-SourcesPlus&type=Date&theme=dark" />
  <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=HHYWYH/LC-SourcesPlus&type=Date" />
  <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=HHYWYH/LC-SourcesPlus&type=Date" />
 </picture>
</a>
