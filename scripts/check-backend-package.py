#!/usr/bin/env python3
"""Audit a finished local installation, including the isolated capture runtime."""
from pathlib import Path
import hashlib
import plistlib
import subprocess
import sys
import zipfile


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def audit(app):
    contents = app / "Contents"
    core = contents / "Helpers/ScreenMoor Mirror.app/Contents"
    sdk = core / "Resources/MirrorSDK"
    vendor = sdk / "lib/hosScrcpy-1.0.20-beta.jar"
    archives = set(contents.rglob("*.jar"))
    # Some JDKs include a filesystem provider as part of jlink's runtime image.
    require(vendor in archives and archives <= {vendor, sdk / "runtime/lib/jrt-fs.jar"}, "Unexpected Java archive in application")
    with zipfile.ZipFile(vendor) as archive:
        require(all(not name.startswith("com/uniscrcpy/") for name in archive.namelist()),
                "Unexpected implementation in vendor component")
    compiled = list(contents.rglob("*.class"))
    require(compiled and all(path.parent == sdk / "classes/screenmoor/sdk" and
            (path.name == "ScreenMoorSDK.class" or path.name.startswith("ScreenMoorSDK$"))
            for path in compiled), "Unexpected JVM classes in application")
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
                ("libjvm", "libjli", "libavcodec", "libMirrorVideo", "libMirrorDock")), "Unexpected native dependencies")
    # The SDK should report a single protocol error for an invalid command without contacting HDC.
    result = subprocess.run([str(core / "MacOS/ScreenMoorCore"), "--mirror-sdk"],
                            input=b'{}\n', capture_output=True, timeout=12)
    require(result.returncode == 0 and result.stdout == bytes([3, 0, 0, 0, 0]), "SDK protocol check failed")
    print("Native workspace, MCP, mirror, Photos and watcher verified. One isolated SDK archive.")


if __name__ == "__main__":
    audit(Path(sys.argv[1]).resolve())
