"""Maintain the optional, per-user ScreenMoor LaunchAgent at its stable path."""

from __future__ import annotations

import contextlib
import fcntl
import filecmp
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


LABEL = "com.puralink.usb-watch"
DOMAIN = f"gui/{os.getuid()}"
SERVICE = f"{DOMAIN}/{LABEL}"


def launchctl(*args, check=True):
    return subprocess.run(["/bin/launchctl", *args], check=check, capture_output=True,
                          text=True, timeout=12).stdout


def verify_signature(app, helper, previous):
    def details(path, option, prefix):
        result = subprocess.run(["/usr/bin/codesign", "-d", option, path], check=True,
                                capture_output=True, text=True)
        lines = (result.stdout + result.stderr).splitlines()
        return next((line[len(prefix):] for line in lines if line.startswith(prefix)), "")

    def verify(path, requirement):
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement, path], check=True)

    team = details(app, "-v", "TeamIdentifier=")
    if not re.fullmatch("[A-Z0-9]{10}", team):
        raise ValueError("ScreenMoor 缺少开发者签名")
    identity = 'identifier "com.taylorchyi.puralink.watch"'
    developer = f'anchor apple generic and certificate leaf[subject.OU] = "{team}"'
    verify(app, f'identifier "com.taylorchyi.puralink" and {developer}')
    verify(helper, f"{identity} and {developer}")
    if previous.exists():
        verify(previous, identity)
        if details(previous, "-v", "Signature=") != "adhoc":
            requirement = details(previous, "-r-", "designated => ")
            if not requirement or details(previous, "-v", "TeamIdentifier=") != team:
                raise ValueError("USB 监听器签名团队不匹配")
            verify(helper, requirement)


class Watcher:
    def __init__(self, home):
        self.app = home / "Applications/ScreenMoor.app"
        self.directory = home / "Library/Application Support/PuraLink/watch"
        self.plist = home / f"Library/LaunchAgents/{LABEL}.plist"
        self.arguments = [str(self.directory / "USBWatch"), str(self.app), str(self.directory / "hdc")]

    def configuration(self):
        if self.plist.is_symlink() or self.directory.is_symlink() or self.directory.parent.is_symlink():
            raise ValueError("拒绝修改链接指向的 USB 监听器")
        if not self.plist.exists():
            return None
        config = plistlib.loads(self.plist.read_bytes())
        if (config.get("Label") != LABEL or config.get("ProgramArguments") != self.arguments
                or config.get("Program", self.arguments[0]) != self.arguments[0]):
            raise ValueError("USB 登录项与 ScreenMoor 的配置不符，已保留原文件")
        return config

    def loaded(self):
        info = launchctl("print", SERVICE, check=False)
        if info and not any(line.strip() == f"program = {self.arguments[0]}" for line in info.splitlines()):
            raise ValueError("USB 登录服务的程序路径不符")
        return info

    def start(self):
        launchctl("bootstrap", DOMAIN, self.plist)
        for _ in range(40):
            info = self.loaded()
            if re.search(r"(?m)^\s*state = running$", info) and re.search(r"(?m)^\s*pid = [1-9]\d*$", info):
                return
            time.sleep(0.1)
        raise RuntimeError("USB 监听器未正常启动")

    def sources(self, candidate=None):
        contents = (candidate or self.app) / "Contents"
        usb = contents / "Resources/hdc/mac-arm64"
        return [contents / "Helpers/USBWatch", usb / "hdc", usb / "libusb_shared.dylib",
                Path(__file__).with_name("puralink-watch.sh")]

    def restart_after_update(self, candidate=None, swap=None):
        # Pause the old job before changing either executable. Restore the app
        # before reloading the previous job if any later step fails.
        with self.refresh(candidate=candidate) as enabled, swap or contextlib.nullcontext():
            if enabled:
                self.start()
            mode = "--background-connect" if enabled else "--background-update"
            subprocess.run(["/usr/bin/open", "-g", "-j", self.app, "--args", mode], check=True, timeout=12)

    @contextlib.contextmanager
    def refresh(self, *, explicit=False, candidate=None):
        config = self.configuration()
        if config is None and not explicit:
            yield False
            return
        disabled = re.search(r'(?m)^\s*"com\.puralink\.usb-watch"\s*=>\s*(disabled|true)\s*$',
                             launchctl("print-disabled", DOMAIN))
        enabled = not disabled and not (config or {}).get("Disabled", False)
        self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd = os.open(self.directory, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with tempfile.TemporaryDirectory(prefix=".update-", dir=self.directory) as tmp:
                stage = Path(tmp)
                files = self.sources(candidate)
                for source in files:
                    dest = self.directory / source.name
                    if dest.is_symlink() or (dest.exists() and not dest.is_file()):
                        raise ValueError(f"USB 监听器路径异常 {source.name}")
                    item = stage / source.name
                    shutil.copyfile(source, item)
                    item.chmod(0o600 if source.suffix == ".dylib" else 0o700)
                    if not filecmp.cmp(source, item, shallow=False):
                        raise ValueError(f"USB 监听器副本校验失败 {source.name}")
                verify_signature(candidate or self.app, stage / "USBWatch", self.directory / "USBWatch")
                loaded = bool(self.loaded())
                if loaded:
                    launchctl("bootout", SERVICE)
                changed = []
                created = False
                try:
                    for source in files:
                        dest = self.directory / source.name
                        old = stage / (source.name + ".old")
                        if dest.exists():
                            os.link(dest, old)
                        os.replace(stage / source.name, dest)
                        changed.append((dest, old))
                    if config is None:
                        self.plist.parent.mkdir(parents=True, exist_ok=True)
                        with self.plist.open("xb") as stream:
                            created = True
                            plistlib.dump(dict(Label=LABEL, ProgramArguments=self.arguments, RunAtLoad=True,
                                               KeepAlive=True, StandardOutPath="/dev/null",
                                               StandardErrorPath="/dev/null"), stream)
                    yield enabled
                except BaseException:
                    if self.loaded():
                        launchctl("bootout", SERVICE)
                    for dest, old in reversed(changed):
                        if old.exists():
                            os.replace(old, dest)
                        else:
                            dest.unlink()
                    if created:
                        self.plist.unlink()
                    if loaded and enabled:
                        self.start()
                    raise
        finally:
            os.close(fd)
        print("ScreenMoor USB 监听器已同步并启动" if enabled else "ScreenMoor USB 监听器已同步，保持停用")

    def uninstall(self):
        if self.configuration() is None:
            return
        if self.loaded():
            launchctl("bootout", SERVICE)
        self.plist.unlink()
        for source in self.sources():
            (self.directory / source.name).unlink(missing_ok=True)
        with contextlib.suppress(OSError):
            self.directory.rmdir()
        print("已卸载 ScreenMoor USB 监听器")


if __name__ == "__main__":
    watcher = Watcher(Path.home())
    if sys.argv[1:] == ["install"]:
        with watcher.refresh(explicit=True) as enabled:
            if enabled:
                watcher.start()
    elif sys.argv[1:] == ["uninstall"]:
        watcher.uninstall()
    elif sys.argv[1:] == ["status"]:
        print("已运行" if re.search(r"(?m)^\s*state = running$", watcher.loaded()) else "未运行")
    else:
        sys.exit("用法: install-puralink-watch.sh install|uninstall|status")
