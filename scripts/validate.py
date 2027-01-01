#!/usr/bin/env python3
"""Offline validation for 源+ 2.0 (Add-on dylib only)."""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
failures = []

def check(condition, message):
    print(("PASS " if condition else "FAIL ") + message)
    if not condition:
        failures.append(message)

text = (ROOT / "project.yml").read_text(encoding="utf-8")
check('MARKETING_VERSION: "2.1.0"' in text, "version is 2.1.0")
check('CURRENT_PROJECT_VERSION: "4"' in text, "build number is 4")
catalog = (ROOT / "LCSourcesPlugin" / "PluginCatalog.swift").read_text(
    encoding="utf-8")
check('LCPluginVersion=2.1.0' in catalog, "version marker embedded")
check('LCPluginBuild=4' in catalog, "build marker embedded")
check('PluginOneTapImportEnabled' in catalog,
      "one-tap import opt-in present")
check('PluginSourceEnabled' in catalog
      and 'PluginReleaseNotesCache' in catalog,
      "plugin source switch + notes cache present")
check("library.dynamic" in text and "type: application" not in text,
      "dylib-only target")
check("com.jhon.sourcesplus" in text, "bundle id renamed")
check("-Wl,-adhoc_codesign" in text, "signature space reserved")

bootstrap = (ROOT / "LCSourcesPluginDylib" / "DylibBootstrap.m").read_text(encoding="utf-8")
coordinator = (ROOT / "LCSourcesPluginDylib" / "DylibCoordinator.swift").read_text(encoding="utf-8")
check('LCPluginVersion=2.1.0' in bootstrap and 'LCPluginBuild=4' in bootstrap,
      "used C-string markers embedded")
check("UIAddOns" in bootstrap and "sourcesplus" in bootstrap,
      "add-on registration present")
check("NativeSourcesButton" not in coordinator,
      "overlay mode removed")
for forbidden in ["NSTimer", "Timer.scheduledTimer", "CADisplayLink"]:
    check(forbidden not in coordinator and forbidden not in bootstrap,
          f"no polling ({forbidden} absent)")

print()
if failures:
    print(f"{len(failures)} check(s) FAILED")
    sys.exit(1)
print("All checks passed.")
