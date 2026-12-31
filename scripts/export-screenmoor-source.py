#!/usr/bin/env python3
"""Create a local, reviewable ScreenMoor source archive from HEAD only.

This deliberately creates no Git repository and never invokes a network tool.
Proprietary device tools must be obtained separately by anyone building the app.
"""

from __future__ import annotations

import argparse
import os
import tempfile
import re
import subprocess
import sys
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TARGET = ROOT / "target"
REQUIRED = {
    "CONTRIBUTING.md", ".github/workflows/screenmoor-checks.yml",
    "src/capture/ScreenMoorCapture.c", "src/test/capture/ScreenMoorCaptureTest.c",
    "scripts/build-capture.sh", "scripts/check-backend-package.py",
    "scripts/build-mirror-sdk.sh", "src/sdk/ScreenMoorSDK.java", "src/test/sdk/ScreenMoorSDKTest.java",
    "src/sdk/ScreenMoorStream.java", "src/test/sdk/ScreenMoorStreamTest.java",
    *(f"src/main/swift/Backend{part}.swift" for part in
      ("Core", "Types", "Channel", "Workspace", "Jobs", "Mirror", "Socket", "MCP",
       "Device", "Metrics", "Files", "Transfers", "MTP", "Gallery", "Photos")),
    *(f"src/test/swift/Backend{part}Test.swift" for part in
      ("Device", "Metrics", "MTP", "Files", "Photos", "MCP", "Workspace")),
    *(f"src/main/swift/NativeMirror{part}.swift" for part in
      ("App", "Session", "Device", "SDK", "Transport", "Control", "Fallback", "Input", "Gestures", "Overlay", "Window", "Playout", "Video")),
    *(f"src/test/swift/NativeMirror{part}Test.swift" for part in
      ("Session", "Device", "SDK", "Control", "Fallback", "Input", "Gestures", "Overlay", "Window", "Video")),
    "scripts/workspace-sources.sh", "scripts/test-source-export.py",
    "scripts/build-puralink.sh", "scripts/install-puralink.sh", "scripts/puralink-watch-test.sh",
    "scripts/install-puralink-watch.sh", "scripts/puralink-watch.sh",
    "scripts/usb_watch.py", "scripts/test-usb-watch.py",
    ".gitignore", "README.md", "README.en.md", "LICENSE", "THIRD-PARTY-NOTICES.md",
    "llms.txt", "AGENTS.md", "docs/BUILD.md",
    "src/main/swift/ScreenMoorMark.swift",
    "scripts/WorkspaceCapture.swift", "scripts/MirrorCapture.swift", "scripts/MakePromo.swift",
    "scripts/render-media.sh", "scripts/export-screenmoor-source.py", "scripts/capture-workspace.sh",
    "scripts/workspace-demo.py", "scripts/DemoChapters.swift", "scripts/USBCat.swift",
    "scripts/RoundDemo.swift", "scripts/HelpCapture.swift",
}
MEDIA = {"screenmoor-zh.png", "usb-cat.png", "usb-cat-loop.gif", "screenmoor.gif", "workspace.png", "mirror.png", "workspace-dark.png", "screenmoor-social.png", "screenmoor-en.gif", "workspace-en.png", "workspace-dark-en.png", "mirror-en.png"}
MEDIA.update(f"demo-{key}-{lang}.gif" for key in ("start", "mirror", "photos", "files", "help", "faq", "credits") for lang in ("zh", "en"))
MEDIA.update({"screenmoor-icon.png", "nav-source.svg", "nav-license.svg"})
MEDIA.update(f"nav-{key}-{lang}.svg" for key in ("mirror", "photos", "files", "lang", "setup", "notices")
             for lang in ("zh", "en"))
SCRIPTS = {
    "build-puralink.sh", "check-puralink-mcp.py", "install-puralink-watch.sh",
    "install-puralink.sh", "puralink-watch-test.sh", "puralink-watch.sh",
    "screenmoor-icon.swift", "WorkspaceCapture.swift", "MirrorCapture.swift",
    "RoundDemo.swift", "HelpCapture.swift", "build-capture.sh",
    "MakePromo.swift", "render-media.sh", "export-screenmoor-source.py", "capture-workspace.sh", "workspace-demo.py", "DemoChapters.swift", "USBCat.swift",
}
TEXT_EXTENSIONS = {".c", ".java", ".swift", ".md", ".svg", ".txt", ".py", ".sh", ".yml"}
PRIVATE_PATTERNS = {
    "absolute workstation path": re.compile(rb"/(?:Users|Volumes|private/var)/[A-Za-z0-9_. -]+"),
    "device serial": re.compile(rb"\b7EQ[A-Za-z0-9]{8,}\b"),
}


def git(*args: str) -> bytes:
    return subprocess.check_output(["git", *args], cwd=ROOT)


def allowed(path: str) -> bool:
    if any(part in {"", ".", "..", ".git", "target"} for part in path.split("/")) or "\\" in path:
        return False
    if path in REQUIRED:
        return True
    if path.startswith("docs/media/"):
        return path.split("/")[-1] in MEDIA and path.count("/") == 2
    if path.startswith("scripts/"):
        return path.split("/")[-1] in SCRIPTS and path.count("/") == 1
    if path.startswith("src/main/swift/") or path.startswith("src/test/swift/"):
        return path.endswith(".swift") and path.count("/") == 3
    return False


def entries(revision: str) -> dict[str, tuple[str, int, int]]:
    found = {}
    for row in git("ls-tree", "-r", "--long", "-z", revision).split(b"\0"):
        if not row:
            continue
        metadata, raw_name = row.split(b"\t", 1)
        name = raw_name.decode("utf-8")
        if not allowed(name):
            raise ValueError(f"unreviewed tracked file: {name}")
        mode, kind, oid, length = metadata.decode("ascii").split()
        if mode not in {"100644", "100755"} or kind != "blob":
            raise ValueError(f"non-regular source entry: {name}")
        if int(length) > (30_000_000 if name.startswith("docs/media/") else 1_000_000):
            raise ValueError(f"source entry exceeds size cap: {name}")
        found[name] = (oid, int(length), int(mode, 8))
    missing = REQUIRED - found.keys()
    missing.update("docs/media/" + file for file in MEDIA if "docs/media/" + file not in found)
    if missing:
        raise ValueError("missing required HEAD files: " + ", ".join(sorted(missing)))
    return found


def audit(name: str, data: bytes) -> list[str]:
    if name.endswith(".png") or name.endswith(".gif"):
        return []  # Listed product media require separate visual review before publication.
    if Path(name).suffix not in TEXT_EXTENSIONS and name not in {"LICENSE", ".gitignore"}:
        return ["unexpected extension"]
    try:
        data.decode("utf-8")
    except UnicodeDecodeError:
        return ["not UTF-8 text"]
    issues = [label for label, pattern in PRIVATE_PATTERNS.items() if pattern.search(data)]
    if name in {"README.md", "README.en.md"}:
        if b"assets/images/" in data:
            issues.append("references excluded upstream image assets")
        if b"PURALINK.md" in data:
            issues.append("references local-only usage notes")
    return issues


def checked_blob(name: str, entry: tuple[str, int, int]) -> bytes:
    oid, length, _ = entry
    data = git("cat-file", "blob", oid)
    issues = audit(name, data)
    if len(data) != length:
        issues.append("blob size mismatch")
    if (name == "LICENSE" and b"taxiao" not in data) or (
        name == "README.md" and b"taxiao213/uniscrcpy" not in data
    ):
        issues.append("missing upstream attribution")
    if issues:
        raise ValueError(f"{name}: " + ", ".join(issues))
    return data


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--check", action="store_true", help="audit HEAD without writing an archive")
    options.add_argument("--output", type=Path, help="new .zip directly inside target")
    args = parser.parse_args()
    # Pin once so another checkout or commit cannot change the selected tree mid-export.
    commit = git("rev-parse", "--verify", "HEAD^{commit}").decode().strip()
    revision = commit[:12]
    selected = entries(commit)
    if args.check:
        for name, entry in selected.items():
            checked_blob(name, entry)
        print(f"Source audit passed for {len(selected)} files at {revision}")
        return 0

    destination = (args.output or TARGET / f"ScreenMoor-source-{revision}.zip").absolute()
    if TARGET.is_symlink() or destination.parent != TARGET or destination.suffix != ".zip":
        parser.error("output must be a .zip directly inside the local target directory")
    if destination.exists() or destination.is_symlink():
        parser.error("refusing to overwrite an existing archive")
    TARGET.mkdir(exist_ok=True)
    prefix = f"ScreenMoor-source-{revision}/"
    with tempfile.TemporaryDirectory(dir=TARGET) as staging:
        candidate = Path(staging) / "source.zip"
        with zipfile.ZipFile(candidate, "x") as archive:
            for name in sorted(selected):
                info = zipfile.ZipInfo(prefix + name, (1980, 1, 1, 0, 0, 0))
                info.external_attr = selected[name][2] << 16
                archive.writestr(info, checked_blob(name, selected[name]),
                                 compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
        with zipfile.ZipFile(candidate) as archive:
            if archive.namelist() != [prefix + name for name in sorted(selected)] or archive.testzip():
                raise ValueError("archive manifest or integrity check failed")
        # Publish the verified file locally without overwriting an existing destination.
        os.link(candidate, destination)
    print(f"Local source candidate: {destination} ({len(selected)} HEAD files, {revision})")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        raise SystemExit(str(error))
