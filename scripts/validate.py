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

import re

text = (ROOT / "project.yml").read_text(encoding="utf-8")
# Single source of truth: project.yml. Everything else must match it.
version_m = re.search(r'MARKETING_VERSION:\s*"([^"]+)"', text)
build_m = re.search(r'CURRENT_PROJECT_VERSION:\s*"([^"]+)"', text)
check(version_m is not None, "MARKETING_VERSION present in project.yml")
check(build_m is not None, "CURRENT_PROJECT_VERSION present in project.yml")
VERSION = version_m.group(1) if version_m else ""
BUILD = build_m.group(1) if build_m else ""
catalog = "\n".join(
    p.read_text(encoding="utf-8")
    for p in sorted((ROOT / "LCSourcesPlugin").glob("*.swift")))
check(f'LCPluginVersion={VERSION}' in catalog,
      f"version marker matches project.yml ({VERSION})")
check(f'LCPluginBuild={BUILD}' in catalog,
      f"build marker matches project.yml ({BUILD})")
content = (ROOT / "LCSourcesPlugin" / "ContentView.swift").read_text(
    encoding="utf-8")
menu = f"v{VERSION} ({BUILD})" if BUILD not in ("", "0") else f"v{VERSION}"
check(menu in content, f"menu version matches project.yml ({menu})")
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
check(f'LCPluginVersion={VERSION}' in bootstrap and f'LCPluginBuild={BUILD}' in bootstrap,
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
