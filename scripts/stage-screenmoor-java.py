#!/usr/bin/env python3
"""Stage only reviewed Java sources and resources for the local Mac app.

The public source archive has no Git metadata. A checkout uses its index as the
source inventory, while an archive uses the same allowlist as source export.
The bytes copied are always the current working files, including local edits.
"""

from __future__ import annotations

import argparse
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import zipfile

sys.dont_write_bytecode = True


ROOT = Path(__file__).resolve().parent.parent
STAGE_MARKER = ".screenmoor-java-stage"
DEVICE_COMPONENTS = (
    "src/main/resources/hdc/mac-arm64/hdc",
    "src/main/resources/hdc/mac-arm64/libusb_shared.dylib",
    "src/main/resources/lib/hosScrcpy-1.0.20-beta.jar",
)
RESOURCES = (
    "src/main/resources/app.properties",
    "src/main/resources/css/screenmoor-mirror.css",
    "src/main/resources/css/unified-theme.css",
    "src/main/resources/i18n/messages_en.properties",
    "src/main/resources/i18n/messages_zh.properties",
    "src/main/resources/icon.png",
    "src/main/resources/logback.xml",
    "src/main/resources/pura-log.xml",
)
EXCLUDED_CLASSES = (
    "com/uniscrcpy/App.class",
    "com/uniscrcpy/Launcher.class",
    "com/uniscrcpy/adapter/AdapterRegistry.class",
    "com/uniscrcpy/adapter/BatchDirectOps.class",
    "com/uniscrcpy/cli/",
    "com/uniscrcpy/adapter/android/",
    "com/uniscrcpy/adapter/ios/",
    "com/uniscrcpy/ui/ControlCenterView.class",
    "com/uniscrcpy/ui/Icons.class",
)
REQUIRED_JAR_ENTRIES = (
    "com/uniscrcpy/pura/PuraLink.class",
    "com/uniscrcpy/pura/Workspace.class",
    "com/uniscrcpy/pura/NativeMirrorHost.class",
    "com/uniscrcpy/adapter/harmony/MirrorSdk.class",
    "com/uniscrcpy/pura/DesktopBridge.class",
    "com/uniscrcpy/pura/PhoneMcp.class",
    "com/uniscrcpy/pura/PhotoSync.class",
    "com/uniscrcpy/adapter/harmony/PhoneFiles.class",
    "com/uniscrcpy/adapter/harmony/PhoneGallery.class",
    "com/uniscrcpy/core/decode/AvcAccessUnit.class",
    "com/uniscrcpy/core/decode/AvcPlayback.class",
    "com/uniscrcpy/core/decode/MacVideo.class",
    "com/uniscrcpy/core/decode/H264Decoder.class",
    "com/uniscrcpy/core/decode/H265Decoder.class",
    "com/uniscrcpy/ui/MirrorWindow.class",
    "com/uniscrcpy/ui/ScreenMoorMirror.class",
    "css/screenmoor-mirror.css", "css/unified-theme.css",
    "i18n/messages_en.properties", "i18n/messages_zh.properties",
    "icon.png", "app.properties", "pura-log.xml",
    "LICENSE", "THIRD-PARTY-NOTICES.md",
    "hdc/mac-arm64/hdc", "hdc/mac-arm64/libusb_shared.dylib",
    "lib/hosScrcpy-1.0.20-beta.jar",
)


def source_allowlist():
    spec = importlib.util.spec_from_file_location(
        "screenmoor_source_export", ROOT / "scripts/export-screenmoor-source.py"
    )
    if spec is None or spec.loader is None:
        raise ValueError("source export allowlist unavailable")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.allowed


def tracked_paths(root: Path) -> set[str] | None:
    if not (root / ".git").exists():
        return None
    result = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z",
         "--", "src/main/java"],
        cwd=root, check=True, capture_output=True,
    )
    return {name.decode("utf-8") for name in result.stdout.split(b"\0") if name}


def java_paths(root: Path) -> list[str]:
    allow = source_allowlist()
    indexed = tracked_paths(root)
    if indexed is None:
        candidates = {p.relative_to(root).as_posix() for p in
                      (root / "src/main/java").rglob("*.java")}
        rejected = sorted(path for path in candidates if not allow(path))
        if rejected:
            raise ValueError("unreviewed Java sources in archive: " + ", ".join(rejected))
    else:
        candidates = indexed
    paths = sorted(path for path in candidates if allow(path) and path.endswith(".java"))
    if not paths or "src/main/java/com/uniscrcpy/pura/PuraLink.java" not in paths:
        raise ValueError("ScreenMoor Java entry point missing")
    return paths


def copy_file(root: Path, stage: Path, name: str) -> None:
    source = root / name
    if not source.is_file() or source.is_symlink() or any(
        part.is_symlink() for part in source.parents if part != root and root in part.parents
    ):
        raise ValueError(f"missing or linked build input: {name}")
    target = stage / name
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)


def stage_sources(root: Path, stage: Path) -> list[str]:
    if stage.exists() and any(stage.iterdir()):
        raise ValueError(f"stage directory is not empty: {stage}")
    stage.mkdir(parents=True, exist_ok=True)
    (stage / STAGE_MARKER).write_text("ScreenMoor Java build stage\n")
    paths = java_paths(root)
    for name in ("pom.xml", "LICENSE", "THIRD-PARTY-NOTICES.md",
                 *RESOURCES, *DEVICE_COMPONENTS, *paths):
        copy_file(root, stage, name)
    return paths


def remove_stage(root: Path, stage: Path) -> None:
    target = root / "target"
    if (stage.is_symlink() or stage.parent.resolve() != target.resolve()
            or not stage.name.startswith("package.")
            or (stage / STAGE_MARKER).read_text() != "ScreenMoor Java build stage\n"):
        raise ValueError(f"refusing to remove unowned stage: {stage}")
    shutil.rmtree(stage)


def audit_jar(path: Path) -> None:
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        forbidden = [name for name in names if any(
            name == prefix or name.startswith(prefix.removesuffix(".class") + "$")
            if prefix.endswith(".class") else name.startswith(prefix)
            for prefix in EXCLUDED_CLASSES
        )]
        if forbidden:
            raise ValueError("excluded Java classes in app jar: " + ", ".join(forbidden[:10]))
        for required in REQUIRED_JAR_ENTRIES:
            if required not in names:
                raise ValueError(f"missing app jar entry: {required}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", nargs="?", type=Path)
    parser.add_argument("--audit-jar", type=Path)
    parser.add_argument("--remove-stage", type=Path)
    args = parser.parse_args()
    if args.remove_stage:
        remove_stage(ROOT, args.remove_stage)
    elif args.audit_jar:
        audit_jar(args.audit_jar)
        print(f"ScreenMoor Java archive audited: {args.audit_jar}")
    elif args.stage:
        paths = stage_sources(ROOT, args.stage)
        print(f"Staged {len(paths)} reviewed Java files with selected Mac resources")
    else:
        parser.error("provide a stage directory or --audit-jar")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
