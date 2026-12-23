#!/usr/bin/env python3
"""Link Frameworks/MyDouyinCore.xcframework into project.yml when it exists.

The 抖音/人人视频 core is a ~33 MB static xcframework built by
.github/workflows/build-core-ipa.yml (from margbug01/MyDouyin), so it is not
committed. Without it project.yml stays untouched and the app builds with the
「内核未内置」 state; with it, XcodeGen links the framework and
`#if canImport(MyDouyinCore)` turns on in STV/Providers/CoreMode.
"""
from __future__ import annotations

import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PROJECT = ROOT / "project.yml"
FRAMEWORK = ROOT / "Frameworks" / "MyDouyinCore.xcframework"
ANCHOR = """      - package: MPVKit
        product: MPVKit
"""
DEPENDENCY = """      - framework: Frameworks/MyDouyinCore.xcframework
        embed: false
"""


def main() -> int:
    text = PROJECT.read_text(encoding="utf-8")
    present = FRAMEWORK.is_dir()
    already = "MyDouyinCore.xcframework" in text

    if present and not already:
        if ANCHOR not in text:
            print("project.yml: MPVKit anchor not found", file=sys.stderr)
            return 1
        text = text.replace(ANCHOR, ANCHOR + DEPENDENCY, 1)
        PROJECT.write_text(text, encoding="utf-8")
        print("linked Frameworks/MyDouyinCore.xcframework")
    elif not present and already:
        text = "\n".join(line for line in text.splitlines() if "MyDouyinCore.xcframework" not in line) + "\n"
        PROJECT.write_text(text, encoding="utf-8")
        print("unlinked MyDouyinCore.xcframework (not present)")
    else:
        print("no change" + (" (framework present)" if present else " (framework absent)"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
