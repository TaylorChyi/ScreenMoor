"""Exercise real watcher replacements in a disposable home, with no login or USB access."""

import contextlib
import fcntl
import os
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from usb_watch import DOMAIN, LABEL, SERVICE, Watcher


class WatcherUpdateTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.w = Watcher(Path(temp.name) / "User & Test")
        self.w.app.mkdir(parents=True)
        self.build("one")
        self.running = self.disabled = self.fail_start = False
        self.events = []
        for name, options in [("launchctl", {"side_effect": self.launchctl}),
                              ("verify_signature", {}), ("subprocess.run", {})]:
            mock = patch("usb_watch." + name, **options)
            setattr(self, name.split(".")[-1] + "_mock", mock.start())
            self.addCleanup(mock.stop)

    def build(self, version):
        for source in self.w.sources()[:3]:
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text(source.name + version)

    def launchctl(self, action, target, *args, **kwargs):
        self.assertEqual(target, SERVICE if action in ("print", "bootout") else DOMAIN)
        if action == "print-disabled":
            return f'"{LABEL}" => disabled' if self.disabled else ""
        if action == "print":
            return f"program = {self.w.arguments[0]}\nstate = running\npid = 20" if self.running else ""
        self.events.append(action)
        if action == "bootout":
            self.assertTrue(self.running)
            self.running = False
        else:
            self.assertEqual((action, args), ("bootstrap", (self.w.plist,)))
            self.assertFalse(self.running or self.disabled)
            if self.fail_start:
                self.fail_start = False
                raise RuntimeError("bootstrap failed")
            self.running = True

    def enable(self):
        with self.w.refresh(explicit=True) as enabled:
            self.assertTrue(enabled)
            self.w.start()
        self.assertTrue(self.running)
        self.events.clear()

    def snapshot(self):
        return {p.name: p.read_bytes() for p in self.w.directory.iterdir()}

    def test_opt_out_and_first_install(self):
        self.w.restart_after_update()
        self.assertFalse(self.w.plist.exists() or self.w.directory.exists())
        self.launchctl_mock.assert_not_called()
        self.assertEqual(self.run_mock.call_args.args[0][-1], "--background-update")

    def test_every_update_including_same_version(self):
        self.enable()
        original = self.w.plist.read_bytes()
        for version in ["two", "two", "three"]:
            self.build(version)
            self.w.restart_after_update()
            self.assertEqual(self.snapshot(), {p.name: p.read_bytes() for p in self.w.sources()})
            self.assertEqual(self.w.plist.read_bytes(), original)
            self.assertTrue(self.running)
            self.assertEqual(self.run_mock.call_args.args[0],
                             ["/usr/bin/open", "-g", "-j", self.w.app, "--args", "--background-connect"])
        self.assertEqual(self.events, ["bootout", "bootstrap"] * 3)

    def test_missing_job_and_disabled_override(self):
        self.enable()
        self.running = False
        self.w.restart_after_update()
        self.assertEqual(self.events, ["bootstrap"])
        self.disabled = True
        self.running = False
        self.build("disabled")
        self.w.restart_after_update()
        self.assertFalse(self.running)
        self.assertEqual(self.snapshot(), {p.name: p.read_bytes() for p in self.w.sources()})
        self.assertEqual(self.run_mock.call_args.args[0][-1], "--background-update")

    def test_reject_unrecognised_service_before_replacement(self):
        self.enable()
        data = self.w.configuration()
        data["ProgramArguments"][0] += ".other"
        self.w.plist.write_bytes(plistlib.dumps(data))
        with self.assertRaises(ValueError):
            self.w.restart_after_update()
        self.assertEqual(self.events, [])

    def test_bad_signature_keeps_existing_process(self):
        self.enable()
        old = self.snapshot()
        self.build("invalid")
        self.verify_signature_mock.side_effect = ValueError("signature")
        with self.assertRaisesRegex(ValueError, "signature"):
            self.w.restart_after_update()
        self.assertTrue(self.running)
        self.assertEqual(self.events, [])
        self.assertEqual(self.snapshot(), old)

    def test_bootstrap_failure_restores_previous_watcher(self):
        self.enable()
        old = self.snapshot()
        self.build("broken")
        self.fail_start = True
        with self.assertRaisesRegex(RuntimeError, "bootstrap failed"):
            self.w.restart_after_update()
        self.assertEqual(self.snapshot(), old)
        self.assertTrue(self.running)
        self.run_mock.assert_not_called()

    def test_swap_is_locked_and_finishes_before_launch(self):
        self.enable()
        candidate = self.w.app.with_name("candidate.app")
        for source in self.w.sources(candidate)[:3]:
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text(source.name + "updated")

        @contextlib.contextmanager
        def swap():
            self.assertFalse(self.running)
            for source in self.w.sources(candidate):
                self.assertEqual((self.w.directory / source.name).read_bytes(), source.read_bytes())
            fd = os.open(self.w.directory, os.O_RDONLY)
            try:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
            finally:
                os.close(fd)
            self.run_mock.assert_not_called()
            yield
            self.assertTrue(self.running)
            self.run_mock.assert_called_once()

        self.w.restart_after_update(candidate, swap())

    def test_app_swap_failure_restores_watcher_without_opening_app(self):
        self.enable()
        old = self.snapshot()
        self.build("new")

        @contextlib.contextmanager
        def swap():
            self.assertFalse(self.running)
            if self.w.app.exists():
                raise ValueError("package mismatch")
            yield

        with self.assertRaisesRegex(ValueError, "package mismatch"):
            self.w.restart_after_update(self.w.app, swap())
        self.assertTrue(self.running)
        self.assertEqual(self.snapshot(), old)
        self.run_mock.assert_not_called()

    def test_failed_workspace_restart_and_uninstall(self):
        self.enable()
        old = self.snapshot()
        self.build("new")
        self.run_mock.side_effect = OSError("open failed")
        with self.assertRaisesRegex(OSError, "open failed"):
            self.w.restart_after_update()
        self.assertTrue(self.running)
        self.assertEqual(self.snapshot(), old)
        self.w.uninstall()
        self.assertFalse(self.running or self.w.plist.exists() or self.w.directory.exists())


if __name__ == "__main__":
    unittest.main()
