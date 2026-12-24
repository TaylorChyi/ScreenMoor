#!/usr/bin/env python3
"""Create a local, reviewable ScreenMoor source archive from HEAD only.

This deliberately creates no Git repository and never invokes a network tool.
Proprietary device tools must be obtained separately by anyone building the app.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TARGET = ROOT / "target"
REQUIRED = {
    ".gitignore", "README.md", "README.en.md", "LICENSE", "THIRD-PARTY-NOTICES.md", "pom.xml",
    "llms.txt", "AGENTS.md", "docs/BUILD.md", "src/main/resources/icon.png", "src/main/resources/pura-log.xml",
    "src/main/resources/css/screenmoor-mirror.css", "src/main/swift/ScreenMoorMark.swift",
    "scripts/WorkspaceCapture.swift", "scripts/MirrorCapture.java", "scripts/MakePromo.swift",
    "scripts/render-media.sh", "scripts/export-screenmoor-source.py", "scripts/capture-workspace.sh",
    "scripts/workspace-demo.py", "scripts/DemoChapters.swift", "scripts/USBCat.swift", "scripts/RoundDemo.java",
}
MEDIA = {"screenmoor-zh.png", "usb-cat.png", "usb-cat-loop.gif", "screenmoor.gif", "workspace.png", "mirror.png", "workspace-dark.png", "screenmoor-social.png", "screenmoor-en.gif", "workspace-en.png", "workspace-dark-en.png", "mirror-en.png"}
MEDIA.update(f"demo-{key}-{lang}.gif" for key in ("start", "mirror", "photos", "files", "help", "faq", "credits") for lang in ("zh", "en"))
MEDIA.update({"screenmoor-icon.png", "nav-source.svg", "nav-license.svg"})
MEDIA.update(f"nav-{key}-{lang}.svg" for key in ("mirror", "photos", "files", "lang", "setup", "notices")
             for lang in ("zh", "en"))
SCRIPTS = {
    "build-puralink.sh", "check-puralink-mcp.py", "install-puralink-watch.sh",
    "install-puralink.sh", "puralink-watch-test.sh", "puralink-watch.sh",
    "screenmoor-icon.swift", "WorkspaceCapture.swift", "MirrorCapture.java", "RoundDemo.java",
    "MakePromo.swift", "render-media.sh", "export-screenmoor-source.py", "capture-workspace.sh", "workspace-demo.py", "DemoChapters.swift", "USBCat.swift",
}
JAVA_PACKAGES = ("adapter", "core", "device", "diag", "pura", "ui", "util")
TEST_PACKAGES = ("adapter", "core", "device", "diag", "pura", "ui", "util")
TEXT_EXTENSIONS = {".java", ".swift", ".xml", ".properties", ".md", ".svg", ".txt", ".py", ".sh", ".css"}
UI_SOURCES = {"AboutDialog.java", "MirrorWindow.java", "ScreenMoorMirror.java",
              "SideToolbar.java", "ToolIcons.java", "UiLog.java", "UiStyles.java"}
FIXTURE_TESTS = {"RenderSchedulerTest.java", "H264DecoderTest.java",
                 "DecoderPumpRestartTest.java", "DecoderPumpParamSetsTest.java",
                 "DecoderPumpLiveTest.java", "DecoderPumpResolutionChangeTest.java",
                 "BatchDirectOpsTest.java", "HdcLocatorTest.java", "HosScrcpyLocatorTest.java"}
PRIVATE_PATTERNS = {
    "absolute workstation path": re.compile(rb"/(?:Users|Volumes|private/var)/[A-Za-z0-9_. -]+"),
    "device serial": re.compile(rb"\b7EQ[A-Za-z0-9]{8,}\b"),
}


def git(*args: str) -> bytes:
    return subprocess.check_output(["git", *args], cwd=ROOT)


def allowed(path: str) -> bool:
    if path in REQUIRED:
        return True
    if path.startswith("docs/media/"):
        return path.split("/")[-1] in MEDIA and path.count("/") == 2
    if path.startswith("scripts/"):
        return path.split("/")[-1] in SCRIPTS and path.count("/") == 1
    if path.startswith("src/main/swift/") or path.startswith("src/test/swift/"):
        return path.endswith(".swift") and path.count("/") == 3
    if path.startswith("src/main/java/com/uniscrcpy/"):
        parts = path.split("/")
        if parts[5] not in JAVA_PACKAGES or not path.endswith(".java"):
            return False
        if parts[5] == "adapter":
            return parts[6] == "harmony" or (len(parts) == 7 and parts[6] not in
                                             {"AdapterRegistry.java", "BatchDirectOps.java"})
        if parts[5] == "ui":
            return len(parts) == 7 and parts[6] in UI_SOURCES
        return True
    if path.startswith("src/test/java/com/uniscrcpy/"):
        parts = path.split("/")
        if parts[5] not in TEST_PACKAGES or not path.endswith(".java") or parts[-1] in FIXTURE_TESTS:
            return False
        if parts[5] == "adapter":
            return parts[6] == "harmony" or len(parts) == 7
        if parts[5] == "ui":
            return len(parts) == 7 and (parts[6] == "ScreenMoorMirrorTest.java" or parts[6].startswith("MirrorWindow") or parts[6].startswith("SideToolbar"))
        return True
    if path.startswith("src/main/resources/"):
        return path in {"src/main/resources/icon.png", "src/main/resources/pura-log.xml",
                        "src/main/resources/app.properties", "src/main/resources/logback.xml"} or (
            path.startswith("src/main/resources/i18n/") and path.endswith(".properties")
        ) or path in {"src/main/resources/css/unified-theme.css",
                     "src/main/resources/css/screenmoor-mirror.css"}
    return False


def entries() -> dict[str, tuple[str, int]]:
    found = {}
    for row in git("ls-tree", "-r", "--long", "-z", "HEAD").split(b"\0"):
        if not row:
            continue
        metadata, raw_name = row.split(b"\t", 1)
        name = raw_name.decode("utf-8")
        if not allowed(name):
            continue
        mode, kind, oid, length = metadata.decode("ascii").split()
        if mode not in {"100644", "100755"} or kind != "blob":
            raise ValueError(f"non-regular source entry: {name}")
        if int(length) > (30_000_000 if name.startswith("docs/media/") else 1_000_000):
            raise ValueError(f"source entry exceeds size cap: {name}")
        found[name] = (oid, int(length))
    missing = REQUIRED - found.keys()
    missing.update("docs/media/" + file for file in MEDIA if "docs/media/" + file not in found)
    if missing:
        raise ValueError("missing required HEAD files: " + ", ".join(sorted(missing)))
    return found


def audit(name: str, data: bytes) -> list[str]:
    if name.endswith(".png") or name.endswith(".gif"):
        return []  # Listed product media require separate visual review before publication.
    if Path(name).suffix not in TEXT_EXTENSIONS and name not in {"pom.xml", "LICENSE", ".gitignore"}:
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


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="new .zip inside this project's target directory")
    args = parser.parse_args()
    revision = git("rev-parse", "--short=12", "HEAD").decode().strip()
    destination = (args.output or TARGET / f"ScreenMoor-source-{revision}.zip").resolve()
    TARGET.mkdir(exist_ok=True)
    if destination.parent != TARGET.resolve() or destination.suffix != ".zip":
        parser.error("output must be a .zip directly inside this project's target directory")
    if destination.exists():
        parser.error("refusing to overwrite an existing archive")
    selected = entries()
    blobs = {name: git("cat-file", "blob", oid) for name, (oid, _) in selected.items()}
    issues = []
    for name, content in blobs.items():
        issues.extend(f"{name}: {reason}" for reason in audit(name, content))
        if len(content) != selected[name][1]:
            issues.append(f"{name}: HEAD blob size mismatch")
    if b"taxiao" not in blobs["LICENSE"] or b"taxiao213/uniscrcpy" not in blobs["README.md"]:
        issues.append("upstream Apache authorship must remain in LICENSE and README.md")
    if issues:
        print("Source audit blocked local archive. Review HEAD and retry:", file=sys.stderr)
        for item in issues:
            print("  " + item, file=sys.stderr)
        return 1
    with zipfile.ZipFile(destination, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for name in sorted(blobs):
            info = zipfile.ZipInfo(f"ScreenMoor-source-{revision}/{name}", (1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = (0o100755 if name.startswith("scripts/") and name.endswith((".sh", ".py")) else 0o100644) << 16
            archive.writestr(info, blobs[name], compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    with zipfile.ZipFile(destination) as archive:
        names = archive.namelist()
        if len(names) != len(selected) or any("/.git/" in path or "/target/" in path for path in names):
            raise ValueError("archive manifest check failed")
    print(f"Local source candidate: {destination} ({len(selected)} HEAD files, {revision})")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (subprocess.CalledProcessError, ValueError) as error:
        raise SystemExit(str(error))
