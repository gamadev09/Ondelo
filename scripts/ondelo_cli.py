#!/usr/bin/env python3
"""Simple Ondelo dev CLI for targeted builds, tests, and git inspection."""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GRADLEW = ROOT / ("gradlew.bat" if os.name == "nt" else "gradlew")


def has_android_sdk() -> bool:
    local_props = ROOT / "local.properties"
    if local_props.is_file():
        for raw_line in local_props.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = raw_line.strip()
            if line.startswith("sdk.dir="):
                value = line.split("=", 1)[1].strip()
                # Unescape Android Studio Windows paths (e.g. C\:\\Users\\...)
                value = value.replace("\\:", ":").replace("\\\\", "\\")
                if value and Path(value).is_dir():
                    return True
    for env_key in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        val = os.environ.get(env_key, "").strip()
        if val and Path(val).is_dir():
            return True
    return False


def run_cmd(args: list[str]) -> int:
    print(f"\n> {' '.join(args)}\n", flush=True)
    result = subprocess.run(args, cwd=ROOT)
    return result.returncode


def run_gradle(tasks: list[str], extra_flags: list[str] | None = None) -> int:
    cmd = [str(GRADLEW), *tasks, "--console=plain"]
    if extra_flags:
        cmd.extend(extra_flags)
    return run_cmd(cmd)


def cmd_shared() -> int:
    return run_gradle([":sharedUi:jvmTest"])


def cmd_desktop() -> int:
    return run_gradle([":ondelo-desktop:compileKotlin"])


def cmd_android() -> int:
    if not has_android_sdk():
        print("Android SDK not found in local.properties or environment. Skipping Android tasks.")
        return 1
    return run_gradle(
        [":app:compileProdDebugKotlin", ":app:testProdDebugUnitTest"],
        ["-Pbitchord.bundleWear=false"],
    )


def cmd_all() -> int:
    tasks = [":sharedUi:jvmTest", ":ondelo-desktop:compileKotlin"]
    flags: list[str] = []
    if has_android_sdk():
        tasks.extend([":app:compileProdDebugKotlin", ":app:testProdDebugUnitTest"])
        flags.append("-Pbitchord.bundleWear=false")
    else:
        print("Note: Android SDK not found — running sharedUi tests and desktop compile only.")
    return run_gradle(tasks, flags)


def cmd_status() -> int:
    rc1 = run_cmd(["git", "status", "-sb"])
    rc2 = run_cmd(["git", "log", "--oneline", "origin/tvs-upload-review..HEAD"])
    return rc1 or rc2


def cmd_log() -> int:
    return run_cmd(["git", "log", "--oneline", "-n", "20"])


COMMANDS = {
    "shared": ("Run :sharedUi:jvmTest", cmd_shared),
    "desktop": ("Compile :ondelo-desktop:compileKotlin", cmd_desktop),
    "android": ("Compile & test Android ProdDebug", cmd_android),
    "all": ("Run sharedUi tests, desktop compile, and Android ProdDebug checks", cmd_all),
    "status": ("Show git status and commits ahead of origin/tvs-upload-review", cmd_status),
    "log": ("Show recent git commits", cmd_log),
}


def interactive_menu() -> int:
    keys = list(COMMANDS.keys())
    print("Ondelo Dev CLI")
    print("=" * 40)
    for idx, key in enumerate(keys, start=1):
        desc, _ = COMMANDS[key]
        print(f"  {idx}. {key:<8} - {desc}")
    print("  0. quit")
    try:
        choice = input("\nSelect an option: ").strip().lower()
    except (EOFError, KeyboardInterrupt):
        print()
        return 0
    if choice in ("0", "q", "quit", "exit", ""):
        return 0
    if choice.isdigit():
        idx = int(choice) - 1
        if 0 <= idx < len(keys):
            return COMMANDS[keys[idx]][1]()
    if choice in COMMANDS:
        return COMMANDS[choice][1]()
    print(f"Unknown option: {choice}", file=sys.stderr)
    return 2


def main(argv: list[str]) -> int:
    if not argv:
        return interactive_menu()
    arg = argv[0].lstrip("-").lower()
    if arg in ("h", "help"):
        print("Usage: python scripts/ondelo_cli.py [shared|desktop|android|all|status|log]")
        for key, (desc, _) in COMMANDS.items():
            print(f"  {key:<8} {desc}")
        return 0
    if arg in COMMANDS:
        return COMMANDS[arg][1]()
    print(f"Unknown command: {argv[0]}", file=sys.stderr)
    print("Available commands:", ", ".join(COMMANDS.keys()), file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
