#!/usr/bin/env python3
"""Patch a LiveContainer checkout so it hosts the Hoshino tab.

Usage: python3 patch_lctab.py <path-to-lc-src>

Adds `case hoshino` to LCTabIdentifier and a 5th tab (HoshiRootView) to
LCTabView. Idempotent: running it twice changes nothing.
"""
import pathlib
import sys


def patch(path: pathlib.Path, old: str, new: str, marker: str) -> None:
    text = path.read_text(encoding="utf-8")
    if marker in text:
        print(f"[patch] already applied: {path.name}")
        return
    if old not in text:
        raise SystemExit(f"[patch] anchor not found in {path}: {old[:60]!r}")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")
    print(f"[patch] patched {path.name}")


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit("usage: patch_lctab.py <lc-src>")
    root = pathlib.Path(sys.argv[1]).resolve()
    swiftui = root / "LiveContainerSwiftUI"
    if not swiftui.is_dir():
        raise SystemExit(f"[patch] not a LiveContainer checkout: {root}")

    # 1. Tab identifier
    shared = swiftui / "Utilities" / "Shared.swift"
    patch(
        shared,
        "public enum LCTabIdentifier: Hashable {\n    case sources\n    case apps\n    case tweaks\n    case settings\n}",
        "public enum LCTabIdentifier: Hashable {\n    case sources\n    case apps\n    case tweaks\n    case settings\n    case hoshino\n}",
        "case hoshino",
    )

    # 2. Tab entry
    tab = swiftui / "Views" / "LCTabView.swift"
    anchor = "                .tag(LCTabIdentifier.settings)\n"
    addition = (
        "                .tag(LCTabIdentifier.settings)\n"
        "            HoshiRootView()\n"
        "                .tabItem {\n"
        '                    Label("Hoshino", systemImage: "sparkles")\n'
        "                }\n"
        "                .tag(LCTabIdentifier.hoshino)\n"
    )
    patch(tab, anchor, addition, "HoshiRootView()")

    # 3. Overlay sources must exist
    hoshi_dir = swiftui / "Hoshino"
    files = sorted(p.name for p in hoshi_dir.glob("*.swift")) if hoshi_dir.is_dir() else []
    if "HoshiRootView.swift" not in files:
        raise SystemExit(f"[patch] overlay missing: {hoshi_dir}")
    print(f"[patch] Hoshino overlay files: {', '.join(files)}")


if __name__ == "__main__":
    main()
