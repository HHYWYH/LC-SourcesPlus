#!/bin/sh
# Logic tests; needs macOS swiftc (CI build workflow only builds
# the dylib and does not run these).
set -e
cd "$(dirname "$0")/.."
swiftc -o /tmp/sourcesplus-tests \
  LCSourcesPlugin/Localization.swift \
  LCSourcesPlugin/Models.swift \
  LCSourcesPlugin/VersionComparator.swift \
  LCSourcesPlugin/PluginModels.swift \
  LCSourcesPlugin/PluginMachO.swift \
  LCSourcesPlugin/PluginCatalog.swift \
  LCSourcesPlugin/PluginImport.swift \
  Tests/main.swift
/tmp/sourcesplus-tests
