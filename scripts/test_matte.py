"""Run with /usr/bin/python3 -B scripts/test_matte.py. No production calls."""

import hashlib
import json
import os
import plistlib
import select
import shutil
import signal
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import matte as m

V = "2026.12.17"
TAG = "v" + V
OLD = "2026.12.12"
MOVE = m.move
RUN = m.run
VERIFY = m.verify


def fingerprint(app):
    return {
        str(p.relative_to(app)): (p.stat().st_mode, hashlib.sha256(p.read_bytes()).digest())
        for p in app.rglob("*")
        if p.is_file()
    }


def sign(app, **changes):
    info = app / "Contents/Info.plist"
    data = plistlib.loads(info.read_bytes())
    data.update(changes)
    info.write_bytes(plistlib.dumps(data))
    RUN("codesign", "--force", "--sign", "-", app, stderr=subprocess.PIPE)


class Fixtures(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.tree = Path(cls.tmp.name)
        for folder in ["Sources", "Tests", "Resources", "scripts"]:
            shutil.copytree(m.ROOT / folder, cls.tree / folder)
        shutil.copy(m.ROOT / "Package.swift", cls.tree)
        subprocess.run(
            [cls.tree / "scripts/build-app.sh"],
            check=True,
            env=dict(os.environ, SB_CONFIG="release", SB_VERSION=V, SB_BUILD="100"),
        )
        cls.source = cls.tree / "build/Matte.app"
        cls.zip = cls.tree / f"Matte-{V}.zip"
        RUN("ditto", "-c", "-k", "--norsrc", "--keepParent", cls.source, cls.zip)
        cls.sha = m.digest(cls.zip)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.live = self.root / "Matte.app"
        self.pending = self.root / ".Matte-pending"
        self.previous = self.pending / "previous.app"
        self.new = self.pending / "Matte.app"
        shutil.copytree(self.source, self.live)
        sign(self.live, CFBundleShortVersionString=OLD)
        self.before = fingerprint(self.live)

    def unchanged(self):
        self.assertEqual(fingerprint(self.live), self.before)
        self.assertFalse(self.pending.exists())

    def install(self):
        m.install(self.root, self.source, V)

    def test_T01_T14_T17(self):
        old = self.root / "old.app"
        self.live.rename(old)
        self.install()
        first = self.live.stat().st_ino
        self.install()
        self.assertEqual(self.live.stat().st_ino, first)
        with self.assertRaisesRegex(RuntimeError, "Downgrade"):
            m.install(self.root, old, OLD)
        m.install(self.root, old, OLD, explicit=True)
        self.unchanged()
        backup = next(self.root.glob(".Matte-*/previous.app"))
        with patch.object(m, "move", side_effect=OSError), self.assertRaises(OSError):
            self.install()
        self.assertEqual(fingerprint(backup), fingerprint(self.source))
        link = self.root / "update-matte"
        link.symlink_to(self.tree / "scripts/update-matte.sh")
        self.assertIn("--check", RUN(link, "--help", cwd=self.root))

    def test_T02_T03(self):
        asset = dict(
            id=2,
            state="uploaded",
            digest="sha256:" + self.sha,
            name=self.zip.name,
            size=self.zip.stat().st_size,
        )
        meta = dict(id=1, tag_name=TAG, draft=False, prerelease=False, assets=[asset])
        for changes in [
            dict(assets=[]),
            dict(assets=[asset] * 2),
            dict(draft=True),
            dict(prerelease=True),
            dict(tag_name="v1.2.3"),
            dict(assets=[dict(asset, digest=None)]),
            dict(assets=[dict(asset, state="new")]),
        ]:
            with (
                patch.object(m, "run", return_value=json.dumps(dict(meta, **changes))),
                self.assertRaises(RuntimeError),
            ):
                m.update(self.root, TAG, self.sha, False)
        with patch.object(m, "run", side_effect=OSError), self.assertRaises(OSError):
            m.update(self.root, TAG, self.sha, False)

        def gh(*args, **kw):
            if args[:2] == ("gh", "api"):
                return json.dumps(meta)
            if args[0] == "gh":
                (Path(args[-1]) / self.zip.name).write_bytes(payload)
                return ""
            return RUN(*args, **kw)

        with patch.object(m, "run", side_effect=gh):
            for payload in [b"", b"x" * asset["size"]]:
                with self.assertRaisesRegex(RuntimeError, "SHA-256 mismatch"):
                    m.update(self.root, TAG, self.sha, False)
            payload = self.zip.read_bytes()
            self.unchanged()
            m.update(self.root, None, self.sha, False)
        for item in ["../escape", "/absolute", "other.app", "Matte.app/link"]:
            with zipfile.ZipFile(self.root / "bad.zip", "w") as z:
                z.writestr(item, b"x")
            with self.assertRaises(RuntimeError):
                m.unpack(self.root / "bad.zip", self.root)
        with self.assertRaises(zipfile.BadZipFile):
            m.unpack(self.live / m.BIN, self.root)

    def test_T03_quarantine(self):
        archive = self.root / "blocked.zip"
        shutil.copyfile(self.zip, archive)
        RUN("/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;12345678;MatteTest;", archive)
        with self.assertRaisesRegex(RuntimeError, "Quarantined"):
            m.unpack(archive, self.root / "unpack")
        self.assertIn("com.apple.quarantine", RUN("/usr/bin/xattr", archive))
        self.unchanged()

    def test_T04(self):
        app = self.root / "bad.app"
        shutil.copytree(self.source, app)
        for changes in [
            dict(CFBundleIdentifier="wrong"),
            dict(CFBundlePackageType="bad"),
            dict(CFBundleVersion="0"),
            dict(LSMinimumSystemVersion="999.0"),
            dict(CFBundleShortVersionString="0.0.1"),
        ]:
            sign(app, **changes)
            with self.assertRaises(RuntimeError):
                m.install(self.root, app, V)
            shutil.rmtree(app)
            shutil.copytree(self.source, app)
        (app / "Contents/Resources/Matte.icns").write_bytes(b"broken")
        with self.assertRaises(subprocess.CalledProcessError):
            m.install(self.root, app, V)
        (app / m.BIN).chmod(0o644)
        with self.assertRaises(RuntimeError):
            m.install(self.root, app, V)
        (app / m.BIN).unlink()
        with self.assertRaises(RuntimeError):
            m.install(self.root, app, V)
        (app / "Contents/Info.plist").write_bytes(b"bad")
        with self.assertRaises((subprocess.CalledProcessError, plistlib.InvalidFileException)):
            m.install(self.root, app, V)
        self.unchanged()

    def test_T04_arch_and_T08_protocol(self):
        def intel(*args, **kw):
            if args[0] == "/usr/bin/lipo":
                raise subprocess.CalledProcessError(1, args)
            return RUN(*args, **kw)

        with patch.object(m, "run", side_effect=intel), self.assertRaises(subprocess.CalledProcessError):
            self.install()
        with self.assertRaisesRegex(RuntimeError, "MCP version"):
            m.smoke(self.source, OLD)
        with patch.object(subprocess, "check_output", return_value="noise"), self.assertRaises(ValueError):
            m.smoke(self.source, V)
        self.unchanged()

    def test_T05(self):
        for error in [PermissionError(), OSError(28, "disk full")]:
            with (
                patch.object(
                    m,
                    "run",
                    side_effect=lambda *a: RUN(*a) if a[0] != "/usr/bin/ditto" else self.fail_copy(error),
                ),
                self.assertRaises(OSError),
            ):
                self.install()
            self.unchanged()
        real = m.inode
        with (
            patch.object(m, "inode", side_effect=lambda p: (-1, 0) if p == self.new else real(p)),
            self.assertRaisesRegex(RuntimeError, "Cross-device"),
        ):
            self.install()
        outside = self.root / "outside"
        self.live.rename(outside)
        self.live.symlink_to(outside)
        with self.assertRaises(RuntimeError):
            self.install()
        self.live.unlink()
        self.live.write_text("sentinel")
        with self.assertRaises(RuntimeError):
            self.install()
        self.assertEqual(self.live.read_text(), "sentinel")
        self.assertEqual(fingerprint(outside), self.before)

    def fail_copy(self, error):
        raise error

    def test_T06_T07(self):
        for source in [self.live, self.new]:

            def fail(a, b):
                if a == source:
                    raise OSError("injected rename failure")
                MOVE(a, b)

            with patch.object(m, "move", side_effect=fail), self.assertRaises(OSError):
                self.install()
            self.unchanged()

    def test_T08(self):
        for error in [
            RuntimeError("metadata"),
            subprocess.TimeoutExpired("MCP", 10),
            subprocess.CalledProcessError(1, "MCP"),
            RuntimeError("version"),
        ]:
            with patch.object(m, "verify", side_effect=["100", error]), self.assertRaises(type(error)):
                self.install()
            self.unchanged()
        shutil.rmtree(self.live)
        with patch.object(m, "verify", side_effect=["100", RuntimeError]), self.assertRaises(RuntimeError):
            self.install()
        self.assertFalse(self.live.exists())

    def test_T09_T11(self):
        for sig in [signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGKILL]:
            for source in [self.live, self.new]:

                def stop(a, b):
                    MOVE(a, b)
                    if a == source:
                        os.kill(os.getpid(), sig)

                if sig == signal.SIGKILL:
                    # Separate interpreter avoids forking an active macOS runtime.
                    code = f"""import matte as m,os,signal
from pathlib import Path
move=m.move
def stop(a,b):
    move(a,b)
    if str(a)=={str(source)!r}: os.kill(os.getpid(),signal.SIGKILL)
m.move=stop
m.install(Path({str(self.root)!r}),Path({str(self.source)!r}),{V!r})"""
                    result = subprocess.run(["/usr/bin/python3", "-B", "-c", code], cwd=self.tree / "scripts")
                    self.assertEqual(result.returncode, -sig)
                    with self.assertRaisesRegex(RuntimeError, "interrupted"):
                        self.install()
                    self.assertEqual(fingerprint(self.previous), self.before)
                    if self.live.exists():
                        self.live.rename(self.pending / "interrupted.app")
                    self.previous.rename(self.live)
                    shutil.rmtree(self.pending)
                else:
                    previous = signal.signal(sig, m.interrupted)
                    try:
                        with (
                            patch.object(m, "move", side_effect=stop),
                            self.assertRaises(SystemExit) as caught,
                        ):
                            self.install()
                        self.assertEqual(caught.exception.code, 128 + sig)
                    finally:
                        signal.signal(sig, previous)
                self.unchanged()
                print(sig.name, source, "original verified")

    def test_T10_T12(self):
        def conflict(a, b):
            if a == self.new:
                self.live.mkdir()
            MOVE(a, b)

        with patch.object(m, "move", side_effect=conflict), self.assertRaises(OSError):
            self.install()
        self.assertEqual(fingerprint(self.previous), self.before)
        self.assertEqual(list(self.live.iterdir()), [])
        self.assertTrue(self.new.exists())

    def test_T13_live_mcp(self):
        def request(method):
            proc.stdin.write(json.dumps(dict(jsonrpc="2.0", id=1, method=method)) + "\n")
            proc.stdin.flush()
            self.assertTrue(select.select([proc.stdout], [], [], 5)[0], "MCP timeout")
            return json.loads(proc.stdout.readline())["result"]

        with subprocess.Popen(
            [self.live / m.BIN, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
        ) as proc:
            try:
                self.assertEqual(request("initialize")["serverInfo"]["version"], OLD)
                self.assertEqual(m.idle(self.live, preserve_servers=True), [str(proc.pid)])
                with self.assertRaisesRegex(RuntimeError, f"{proc.pid} MCP"):
                    m.idle(self.live)
                with (
                    patch.object(m, "verify", side_effect=["100", RuntimeError("final check")]),
                    self.assertRaisesRegex(RuntimeError, "final check"),
                ):
                    self.install()
                self.unchanged()
                self.assertEqual(request("ping"), {})
                m.install(self.root, self.source, V, publish=lambda: None)
                self.assertEqual(request("initialize")["serverInfo"]["version"], OLD)
                self.assertIn("export", {tool["name"] for tool in request("tools/list")["tools"]})
                m.smoke(self.live, V)
                self.assertEqual(fingerprint(next(self.root.glob(".Matte-*/previous.app"))), self.before)
            finally:
                proc.communicate(timeout=5)
            self.assertEqual(proc.returncode, 0)

    def test_T13_gui_and_ambiguous(self):
        rows = f"{os.getpid()} python test\n41 ScreenshotBuilde {self.live / m.BIN} --mcp\n"
        for args in [str(self.live / m.BIN), "ScreenshotBuilder --mcp", f"{self.live / m.BIN} file --mcp"]:
            with patch.object(m, "run", return_value=rows + "42 ScreenshotBuilde " + args):
                with self.assertRaisesRegex(RuntimeError, "42 "):
                    m.idle(self.live, preserve_servers=True)
        with patch.object(m, "run", side_effect=OSError), self.assertRaises(OSError):
            m.idle(self.live, preserve_servers=True)
        self.unchanged()

    def test_T13_dev_and_late_start(self):
        with subprocess.Popen([self.source / m.BIN, "--mcp"], stdin=subprocess.PIPE) as proc:
            try:
                result = subprocess.run(
                    [self.tree / "scripts/build-app.sh"],
                    capture_output=True,
                    text=True,
                    env=dict(os.environ, SB_CONFIG="release"),
                    check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(str(proc.pid) + " MCP", result.stderr)
            finally:
                proc.communicate(timeout=5)
        with (
            patch.object(m, "idle", side_effect=[None, RuntimeError("late GUI")]),
            self.assertRaisesRegex(RuntimeError, "late GUI"),
        ):
            m.install(self.root, self.source, V, publish=lambda: None)
        self.unchanged()

    def test_T12_concurrent(self):
        code = f"import matte; from pathlib import Path; matte.install(Path('{self.root}'), Path('{self.source}'), '{V}')"

        def contender():
            result = subprocess.run(
                ["zsh", "-c", 'exec /usr/bin/python3 -B -c "$1"', "_", code],
                cwd=self.tree / "scripts",
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Busy or interrupted", result.stderr)

        m.install(self.root, self.source, V, publish=contender)
        self.assertEqual(fingerprint(self.live), fingerprint(self.source))

    def test_T15_T16(self):
        commit = "a" * 40
        calls = []

        def git(cmd, *args):
            if cmd == "ls-remote":
                return "" if args[1].startswith("refs/tags/") and not calls else commit + " refs"
            return {
                "branch": "main",
                "status": "",
                "fetch": "",
                "rev-parse": commit,
                "tag": existing,
                "rev-list": "100",
            }[cmd]

        def fake(*args, **kw):
            if args[0] == "gh":
                calls.append(args)
                self.assertEqual(args[args.index("--target") + 1], commit)
                if fail == "network":
                    raise OSError("ambiguous response")
                return ""
            if (fail == "sign" and args[0] == "/usr/bin/codesign") or (
                fail == "compress" and args[0] == "/usr/bin/ditto"
            ):
                raise OSError(fail)
            return RUN(*args, **kw)

        def local(a, b):
            if a == self.new:
                raise OSError("local error after publication")
            MOVE(a, b)

        def mock_build(*args, **kw):
            if fail == "build":
                raise OSError("build error")
            shutil.copytree(self.source, Path(args[0][0]).parents[1] / "build/Matte.app")

        real_run = subprocess.run

        def dispatch(args, **kw):
            if str(args[0]).endswith("build-app.sh"):
                return mock_build(args, **kw)
            return real_run(args, **kw)

        # Synthetic archive and git commands. Never use release credentials.
        with (
            patch.object(m, "ROOT", self.tree),
            patch.object(m, "git", side_effect=git),
            patch.object(m, "run", side_effect=fake),
            patch.object(m, "move", side_effect=local),
            patch.object(subprocess, "run", side_effect=dispatch),
        ):
            existing = TAG
            for value in ["1.2.3.4", "bad", V]:
                with self.assertRaises(RuntimeError):
                    m.release(self.root, value)
            existing = ""
            for fail in ["build", "sign", "compress", "network", "metadata", "local"]:
                calls.clear()
                archive = RUN("which", "tar")
                data = subprocess.check_output([archive, "-cf", "-", "scripts"], cwd=self.tree)
                original_output = subprocess.check_output

                def output(args, **kw):
                    if args[0] == "git":
                        return data
                    return original_output(args, **kw)

                def metadata(tag):
                    if fail == "metadata":
                        raise OSError("unconfirmed")
                    path = Path(calls[0][4])
                    return tag, path.name, m.digest(path), path.stat().st_size

                with (
                    patch.object(subprocess, "check_output", side_effect=output),
                    patch.object(m, "metadata", side_effect=metadata),
                    self.assertRaises(OSError),
                ):
                    m.release(self.root, V)
                self.assertEqual(len(calls), int(fail in {"network", "metadata", "local"}))
                self.unchanged()


if __name__ == "__main__":
    unittest.main(verbosity=2)
