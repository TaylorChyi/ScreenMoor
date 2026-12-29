#!/usr/bin/env python3
"""Offline checks for the source export boundary. No device tools or Git credentials."""
import importlib.util
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("source_export", Path(__file__).with_name("export-screenmoor-source.py"))
export = importlib.util.module_from_spec(spec)
spec.loader.exec_module(export)


class SourceExportTest(unittest.TestCase):
    def test_boundaries(self):
        for path in [
            "src/capture/ScreenMoorCapture.c", "src/test/capture/ScreenMoorCaptureTest.c",
            "src/main/swift/NativeMirrorTransport.swift", "src/main/swift/NativeMirrorFallback.swift",
            "src/main/swift/NativeMirrorControl.swift", "src/test/swift/NativeMirrorFallbackTest.swift",
            "src/test/swift/NativeMirrorControlTest.swift", "scripts/build-capture.sh",
            "src/sdk/ScreenMoorSDK.java", "src/test/sdk/ScreenMoorSDKTest.java", "scripts/build-mirror-sdk.sh",
            "src/sdk/ScreenMoorStream.java", "src/test/sdk/ScreenMoorStreamTest.java",
            "src/main/swift/NativeMirrorSDK.swift", "src/test/swift/NativeMirrorSDKTest.swift",
            "scripts/HelpCapture.swift", "scripts/RoundDemo.swift",
            "src/main/swift/BackendMCP.swift", "src/test/swift/BackendFilesTest.swift",
            "scripts/MirrorCapture.swift", "scripts/check-backend-package.py",
            "src/main/swift/TransferQueue.swift",
            "scripts/workspace-sources.sh",
        ]:
            self.assertTrue(export.allowed(path), path)
        for path in [
            "src/main/resources/hdc/mac-arm64/hdc", "src/main/resources/lib/phone.jar",
            "src/sdk/Other.java", "src/test/sdk/OtherTest.java", "src/sdk/ScreenMoorSDK.class",
            "src/main/resources/lib/hosScrcpy-1.0.20-beta.jar", "runtime/bin/java",
            "scripts/RoundDemo.java", "scripts/MirrorCapture.java", "pom.xml",
            "src/main/java/com/uniscrcpy/pura/PhoneMcp.java", "src/main/swift/../secret.swift",
            ".github/workflows/build.yml", ".env", "target/file", "docs/media/private.jpg",
        ]:
            self.assertFalse(export.allowed(path), path)

    def test_unreviewed_file_and_symlink_stop_export(self):
        for row, reason in [
            (b"100644 blob 0 10\tunreviewed.txt\0", "unreviewed"),
            (b"120000 blob 0 10\tREADME.md\0", "non-regular"),
            (b"100644 blob 0 1000001\tREADME.md\0", "size cap"),
        ]:
            with patch.object(export, "git", return_value=row), self.assertRaisesRegex(ValueError, reason):
                export.entries("HEAD")

    def test_audit_private_content(self):
        self.assertIn("absolute workstation path", export.audit("README.md", b"/Users" + b"/sample/Documents"))
        self.assertIn("not UTF-8 text", export.audit("README.md", b"\xff"))
        self.assertTrue(export.audit("app.bin", b"text"))

    def test_zip_is_complete_executable_and_no_clobber(self):
        commit = b"123456789012abcdef"
        content = b"#!/bin/bash\n"
        path = "scripts/install-puralink.sh"
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)
            archive = target / "result.zip"
            with patch.object(export, "TARGET", target), patch.object(export, "entries", return_value={
                path: ("id", len(content), 0o100755)
            }), patch.object(export, "git", side_effect=[commit, content, commit]), patch.object(
                sys, "argv", ["export", "--output", str(archive)]
            ):
                self.assertEqual(0, export.main())
                with zipfile.ZipFile(archive) as opened:
                    entry, = opened.infolist()
                    self.assertEqual(entry.filename, "ScreenMoor-source-123456789012/" + path)
                    self.assertEqual(entry.external_attr >> 16, 0o100755)
                    self.assertEqual(opened.read(entry), content)
                with patch("sys.stderr"), self.assertRaises(SystemExit):
                    export.main()

    def test_failed_audit_leaves_no_archive(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)
            with patch.object(export, "TARGET", target), patch.object(export, "entries", return_value={
                "README.md": ("id", 0, 0o100644)
            }), patch.object(export, "git", side_effect=[b"123456789012", b""]), patch.object(
                sys, "argv", ["export"]
            ), self.assertRaisesRegex(ValueError, "attribution"):
                export.main()
            self.assertEqual([], list(target.iterdir()))


if __name__ == "__main__":
    unittest.main()
