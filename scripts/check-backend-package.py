#!/usr/bin/env python3
"""Audit the native macOS bundle and optional isolated mirror runtime."""
from pathlib import Path
import hashlib
import os
import plistlib
import struct
import subprocess
import sys


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def exported_elf_symbols(data):
    """Read defined dynamic symbols from a little-endian ELF64 shared object."""
    require(len(data) >= 64 and data[:6] == b"\x7fELF\x02\x01" and
            struct.unpack_from("<HH", data, 16) == (3, 183),
            "Capture extension must be an arm64 ELF64 shared object")
    sections_at = struct.unpack_from("<Q", data, 40)[0]
    entry_size, count = struct.unpack_from("<HH", data, 58)
    require(entry_size >= 64 and 0 < count < 256 and
            sections_at <= len(data) and count * entry_size <= len(data) - sections_at,
            "Invalid capture extension section table")
    sections = []
    for index in range(count):
        at = sections_at + index * entry_size
        kind, link = struct.unpack_from("<I", data, at + 4)[0], struct.unpack_from("<I", data, at + 40)[0]
        offset, size = struct.unpack_from("<QQ", data, at + 24)
        require(offset <= len(data) and size <= len(data) - offset,
                "Invalid capture extension section bounds")
        sections.append((kind, link, offset, size, struct.unpack_from("<Q", data, at + 56)[0]))
    symbols = set()
    for kind, link, offset, size, stride in sections:
        if kind != 11:  # SHT_DYNSYM
            continue
        require(link < count and stride >= 24 and size % stride == 0,
                "Invalid capture extension symbols")
        strings = sections[link]
        require(strings[0] == 3, "Invalid capture extension string table")
        blob = data[strings[2]:strings[2] + strings[3]]
        for at in range(offset, offset + size, stride):
            name, = struct.unpack_from("<I", data, at)
            defined, = struct.unpack_from("<H", data, at + 6)
            if defined and name < len(blob):
                end = blob.find(b"\0", name)
                if end >= 0:
                    symbols.add(blob[name:end].decode("ascii", "replace"))
    return symbols


def audit(app):
    contents = app / "Contents"
    core = contents / "Helpers/ScreenMoor Mirror.app/Contents"
    capture = core / "Resources/ScreenMoorCapture.so"
    require(capture.is_file() and not capture.is_symlink() and capture.stat().st_size <= 32 * 1024 * 1024,
            "Missing or oversized capture extension")
    symbols = exported_elf_symbols(capture.read_bytes())
    require({"UiTestExtension_OnInit", "UiTestExtension_OnRun"} <= symbols,
            "Capture extension is missing its UiTest entry points")
    policy = plistlib.loads((core / "Info.plist").read_bytes()).get("ScreenMoorCapturePolicy")
    require(policy in ("native", "extension-first", "sdk-first"), "Missing capture policy")
    sdk = core / "Resources/MirrorSDK"
    vendor = sdk / "lib/hosScrcpy-1.0.20-beta.jar"
    classes = sdk / "classes/screenmoor/sdk"
    runtime = sdk / "runtime"
    if policy == "native":
        require(not sdk.exists() and not sdk.is_symlink(), "Native build contains a mirror SDK")
    else:
        for item in (sdk, classes, runtime, runtime / "legal"):
            require(item.is_dir() and not item.is_symlink(), "Invalid SDK directory")
        for item in (sdk / "bin/ScreenMoorSDK", runtime / "bin/java"):
            require(item.is_file() and not item.is_symlink() and os.access(item, os.X_OK),
                    "Missing mirror launcher")
        require((classes / "ScreenMoorSDK.class").is_file() and
                (classes / "ScreenMoorStream.class").is_file() and
                (runtime / "lib/server/libjvm.dylib").is_file(), "Missing mirror runtime")
        require(vendor.is_file() and not vendor.is_symlink() and
                hashlib.sha256(vendor.read_bytes()).hexdigest() ==
                "aec675b7bc0cf2594cea3b02756d07d6199622a18dc4cfdbdab8f9446863064e",
                "Unexpected hosScrcpy build")
    for path in contents.rglob("*"):
        if not path.is_file():
            continue
        relative = path.relative_to(contents)
        name = path.name.lower()
        parts = {part.lower() for part in relative.parts}
        require(name.endswith(".so") is False or path == capture,
                f"Unexpected shared object: {relative}")
        if sdk in path.parents:
            require(sdk in path.resolve().parents, "Mirror runtime link leaves the bundle")
            if name.endswith(".jar"):
                require(path in (vendor, runtime / "lib/jrt-fs.jar"), f"Unexpected archive: {relative}")
            elif name.endswith(".class"):
                # The startup state and the forwarding call/listener are compiled
                # inside ScreenMoorStream. Keep other stream helper classes out.
                require(path.parent == classes and (path.name in (
                    "ScreenMoorSDK.class", "ScreenMoorStream.class", "ScreenMoorStream$Startup.class",
                    "ScreenMoorStream$1.class", "ScreenMoorStream$1$1.class"
                ) or path.name.startswith("ScreenMoorSDK$")), f"Unexpected class: {relative}")
            else:
                require(path == sdk / "bin/ScreenMoorSDK" or
                        (runtime in path.parents and not name.endswith((".java", ".jmod")) and
                         name != "keytool"), f"Unexpected runtime file: {relative}")
            continue
        require(not (name.endswith((".jar", ".class", ".jmod", ".java")) or
                     name in {"libjvm.dylib", "libjli.dylib", "libjava.dylib", "libzip.dylib",
                              "libnet.dylib", "libnio.dylib", "libverify.dylib", "jspawnhelper",
                              "jimage", "keytool"} or
                     "mirrorsdk" in parts or "runtime" in parts),
                f"Unexpected JVM component: {relative}")
        if path != capture and path.stat().st_size >= 4:
            with path.open("rb") as stream:
                require(stream.read(4) != b"\x7fELF", f"Unexpected ELF file: {relative}")
    for required in ("LICENSE", "THIRD-PARTY-NOTICES.md", "hdc/mac-arm64/hdc", "hdc/mac-arm64/libusb_shared.dylib"):
        require((contents / "Resources" / required).is_file(), f"Missing resource: {required}")
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    library = contents / "Resources/hdc/mac-arm64/libusb_shared.dylib"
    require(not library.is_symlink() and hashlib.sha256(library.read_bytes()).hexdigest() ==
            info.get("ScreenMoorUSBHash"), "Unexpected USB library")
    for executable in [contents / "MacOS/ScreenMoor", core / "MacOS/ScreenMoorCore",
                       core / "MacOS/ScreenMoorMirror", contents / "Helpers/PuraPhotos",
                       contents / "Helpers/USBWatch"]:
        deps = subprocess.check_output(["xcrun", "otool", "-L", str(executable)], text=True)
        require("libswiftCore" in deps and not any(lib in deps for lib in
                ("libjvm", "libjli", "libavcodec", "libMirrorVideo", "libMirrorDock")),
                "Unexpected native dependencies")
    print(f"Native workspace, MCP, mirror, Photos, watcher and capture policy verified ({policy}).")


if __name__ == "__main__":
    audit(Path(sys.argv[1]).resolve())
