#!/usr/bin/env python3
"""Checks for the Java package source boundary; no app or device is launched."""

import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile


sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location(
    "stage_screenmoor_java", ROOT / "scripts/stage-screenmoor-java.py"
)
stage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage)


class PackageStageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        (ROOT / "target").mkdir(exist_ok=True)

    def test_checkout_ignores_local_legacy_sources(self):
        sources = stage.java_paths(ROOT)
        self.assertIn("src/main/java/com/uniscrcpy/pura/PuraLink.java", sources)
        self.assertNotIn("src/main/java/com/uniscrcpy/App.java", sources)
        self.assertFalse(any("/adapter/android/" in p or "/adapter/ios/" in p
                             for p in sources))

    def test_archive_rejects_unreviewed_java(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "target") as temp:
            archive = Path(temp)
            valid = archive / "src/main/java/com/uniscrcpy/pura/PuraLink.java"
            valid.parent.mkdir(parents=True)
            valid.write_text("class PuraLink {}")
            self.assertEqual(stage.java_paths(archive), [
                "src/main/java/com/uniscrcpy/pura/PuraLink.java"
            ])
            rogue = archive / "src/main/java/com/uniscrcpy/adapter/ios/Old.java"
            rogue.parent.mkdir(parents=True)
            rogue.write_text("class Old {}")
            with self.assertRaisesRegex(ValueError, "unreviewed Java sources"):
                stage.java_paths(archive)

    def test_staging_copies_working_files_and_only_selected_resources(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "target") as temp:
            base = Path(temp)
            source = base / "source"
            output = base / "output"
            names = ("pom.xml", "LICENSE", "THIRD-PARTY-NOTICES.md",
                     *stage.RESOURCES, *stage.DEVICE_COMPONENTS,
                     "src/main/java/com/uniscrcpy/pura/PuraLink.java")
            for name in names:
                file = source / name
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_bytes(name.encode())
            old = source / "src/main/resources/adb/mac/adb"
            old.parent.mkdir(parents=True)
            old.write_bytes(b"legacy")
            paths = stage.stage_sources(source, output)
            self.assertEqual(paths, ["src/main/java/com/uniscrcpy/pura/PuraLink.java"])
            self.assertEqual((output / names[-1]).read_bytes(), names[-1].encode())
            self.assertFalse((output / "src/main/resources/adb").exists())
            with self.assertRaisesRegex(ValueError, "not empty"):
                stage.stage_sources(source, output)

    def test_jar_audit_rejects_legacy_classes(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "target") as temp:
            archive = Path(temp) / "app.jar"
            required = stage.REQUIRED_JAR_ENTRIES
            with zipfile.ZipFile(archive, "w") as output:
                for name in required:
                    output.writestr(name, b"test")
            stage.audit_jar(archive)
            with zipfile.ZipFile(archive, "a") as output:
                output.writestr("com/uniscrcpy/adapter/ios/Old.class", b"test")
            with self.assertRaisesRegex(ValueError, "excluded Java classes"):
                stage.audit_jar(archive)

    def test_cleanup_requires_owned_stage(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "target") as temp:
            unowned = Path(temp)
            with self.assertRaisesRegex(ValueError, "unowned stage"):
                stage.remove_stage(ROOT, unowned)
        owned = Path(tempfile.mkdtemp(prefix="package.", dir=ROOT / "target"))
        (owned / stage.STAGE_MARKER).write_text("ScreenMoor Java build stage\n")
        stage.remove_stage(ROOT, owned)
        self.assertFalse(owned.exists())


if __name__ == "__main__":
    unittest.main()
