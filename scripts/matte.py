"""Personal macOS release and update commands. Production paths are fixed in main."""

import argparse
import ctypes
import datetime
import json
import os
import plistlib
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO = "loweffortgeoff/Screenshot-Builder"
BIN = "Contents/MacOS/ScreenshotBuilder"
FILES = {BIN, "Contents/Info.plist", "Contents/Resources/Matte.icns", "Contents/_CodeSignature/CodeResources"}


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def run(*args, **options):
    return subprocess.check_output(args, text=True, **options).strip()


def version(value):
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value), f"Invalid version {value}")
    return tuple(map(int, value.split(".")))


def build_number(value):
    require(re.fullmatch("[1-9][0-9]*", value), f"Invalid build {value}")
    return value


def idle(app, *, preserve_servers=False):
    """Only the installer retains whole bundles. Dev builds delete their output."""
    rows = run("/bin/ps", "-axww", "-o", "pid=,ucomm=,args=").splitlines()
    require(rows and any(row.split()[:1] == [str(os.getpid())] for row in rows), "Cannot inspect processes")
    busy = []
    servers = []
    for row in rows:
        fields = row.split(None, 2)
        if len(fields) < 2 or not fields[1].startswith("ScreenshotBuild"):
            continue
        args = fields[2] if len(fields) == 3 else ""
        # Relative paths, aliases and truncated command lines are ambiguous.
        path, separator, flags = args.partition("/" + BIN)
        known = separator and path.startswith("/") and (not flags or flags.startswith(" "))
        if known and Path(path).resolve() != app.resolve():
            continue
        if preserve_servers and known and flags.split() == ["--mcp"]:
            servers.append(fields[0])
            continue
        busy.append(fields[0] + (" MCP" if "--mcp" in args.split() else " GUI/unknown"))
    hint = (
        "Quit Matte and check any unidentified processes."
        if preserve_servers
        else "Close sessions using this build."
    )
    require(not busy, f"{app} in use ({', '.join(busy)}). {hint}")
    return servers


def smoke(app, expected):
    protocol = "2025-11-25"
    requests = [
        dict(
            id=1,
            method="initialize",
            params=dict(
                protocolVersion=protocol, capabilities={}, clientInfo=dict(name="installer", version="1")
            ),
        ),
        dict(method="notifications/initialized"),
        dict(id=2, method="ping"),
        dict(id=3, method="tools/list"),
    ]
    data = "".join(json.dumps(dict(r, jsonrpc="2.0")) + "\n" for r in requests)
    with tempfile.TemporaryDirectory() as scratch:
        output = subprocess.check_output(
            [app / BIN, "--mcp"],
            input=data,
            text=True,
            timeout=10,
            cwd=scratch,
            env=dict(os.environ, HOME=scratch),
        )
    replies = [json.loads(line) for line in output.splitlines()]
    require(
        [r["id"] for r in replies] == [1, 2, 3]
        and all(r["jsonrpc"] == "2.0" and "error" not in r for r in replies),
        "Invalid MCP replies",
    )
    init, ping, listed = [r["result"] for r in replies]
    require(
        init["protocolVersion"] == protocol
        and init["serverInfo"] == dict(name="matte", version=expected)
        and ping == {}
        and {"get_project", "render_preview", "export"} <= {t["name"] for t in listed["tools"]},
        "MCP version, ping or tool check failed",
    )


def identity(app):
    require(app.is_dir() and not app.is_symlink(), f"Unexpected destination {app}")
    info = app / "Contents/Info.plist"
    for item in (app / "Contents", info, app / "Contents/MacOS", app / BIN):
        require(not item.is_symlink(), f"Unexpected link {item}")
    run("/usr/bin/plutil", "-lint", info)
    meta = plistlib.loads(info.read_bytes())
    require(
        meta["CFBundleIdentifier"] == "com.loweffortapps.screenshotbuilder"
        and meta["CFBundleExecutable"] == "ScreenshotBuilder"
        and meta["CFBundlePackageType"] == "APPL"
        and (app / BIN).is_file()
        and os.access(app / BIN, os.X_OK),
        f"Unexpected app {app}",
    )
    short = meta["CFBundleShortVersionString"]
    version(short)
    return short, build_number(meta["CFBundleVersion"])


def verify(app, expected, build=None):
    short, actual = identity(app)
    require(short == expected and (build is None or actual == build), "Version/build mismatch")
    minimum = plistlib.loads((app / "Contents/Info.plist").read_bytes())["LSMinimumSystemVersion"]
    require(re.fullmatch(r"[0-9]+(\.[0-9]+){0,2}", minimum), "Invalid minimum OS")

    def parts(s):
        return (list(map(int, s.split("."))) + [0, 0])[:3]

    require(parts(minimum) <= parts(run("/usr/bin/sw_vers", "-productVersion")), "Requires macOS " + minimum)
    run("/usr/bin/lipo", app / BIN, "-verify_arch", "arm64")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", app, stderr=subprocess.PIPE)
    smoke(app, expected)
    return actual


def unpack(archive, folder):
    # Only accept the exact files produced by build-app.sh. Never interpret
    # archive-supplied links, permissions, AppleDouble metadata or paths.
    expected = {"Matte.app/" + name for name in FILES}
    directories = {str(p) + "/" for name in expected for p in Path(name).parents if str(p) != "."}
    require(
        "com.apple.quarantine" not in run("/usr/bin/xattr", archive).splitlines(),
        "Quarantined archive. Stop and verify its source.",
    )
    with zipfile.ZipFile(archive) as z:
        names = z.namelist()
        require(
            len(set(names)) == len(names)
            and expected <= set(names) <= expected | directories
            and sum(i.file_size for i in z.infolist()) < 100_000_000,
            "Unexpected ZIP layout",
        )
        for i in z.infolist():
            mode = i.external_attr >> 16
            require(
                i.orig_filename == i.filename and (stat.S_ISDIR(mode) if i.is_dir() else stat.S_ISREG(mode)),
                "Invalid ZIP entry",
            )
            if i.is_dir():
                continue
            dest = folder / i.filename
            require(bool(mode & 0o111) == (i.filename == "Matte.app/" + BIN), "Unexpected executable mode")
            dest.parent.mkdir(parents=True, exist_ok=True)
            with z.open(i) as src, dest.open("xb") as out:
                shutil.copyfileobj(src, out)
            dest.chmod(0o755 if mode & 0o111 else 0o644)
    return folder / "Matte.app"


def move(src, dest):
    # Darwin renamex_np(RENAME_EXCL) cannot nest or replace an unexpected item.
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    if rename(os.fsencode(src), os.fsencode(dest), 0x4):
        raise OSError(ctypes.get_errno(), f"Cannot rename {src} to {dest}")


def inode(path):
    try:
        item = path.lstat()
        return item.st_dev, item.st_ino
    except FileNotFoundError:
        return None


def install(parent, candidate, short, build=None, publish=None, explicit=False):
    live = parent / "Matte.app"
    pending = parent / ".Matte-pending"
    backup = pending / "previous.app"
    new = pending / "Matte.app"
    failed = pending / "failed.app"
    require(
        parent.is_dir() and not parent.is_symlink() and os.access(parent, os.W_OK | os.X_OK),
        f"Need writable directory {parent}",
    )
    try:
        pending.mkdir(mode=0o700)
    except FileExistsError:
        raise RuntimeError(
            f"Busy or interrupted. Inspect {pending} and {live}. If idle and live missing, "
            f"verify {backup} before restoring it. See README."
        )
    history = parent / (".Matte-" + datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
    swapping = False
    try:
        original = inode(live)
        old = identity(live) if original else None
        if old and not explicit:
            require(version(short) >= version(old[0]), "Downgrade requires explicit tag")
        run("/usr/bin/ditto", candidate, new)
        staged = inode(new)
        require(staged[0] == parent.stat().st_dev, "Cross-device staging")
        build = verify(new, short, build)
        if old == (short, build) and not publish:
            verify(live, short, build)
            require((live / BIN).read_bytes() == (new / BIN).read_bytes(), "Same version, different binary")
            print(f"Already installed {short} ({build})")
            return
        if publish:
            idle(live, preserve_servers=True)
            publish()
        (pending / "transaction.json").write_text(
            json.dumps(dict(previous=old, candidate=[short, build], original=original, staged=staged))
        )
        require(inode(live) == original and inode(new) == staged, "Destination or candidate changed")
        servers = idle(live, preserve_servers=True)
        if servers:
            print(
                f"Keeping Matte MCP sessions running (PIDs {', '.join(servers)}). "
                "Existing sessions keep their version. Start a new connection for the update.",
                flush=True,
            )
        swapping = True
        if original:
            move(live, backup)
        move(new, live)
        require(inode(live) == staged, "Unexpected installed app")
        verify(live, short, build)
        move(pending, history)  # commit point
    except BaseException:
        if swapping and inode(pending):
            try:
                if inode(live) == staged:
                    idle(live, preserve_servers=True)
                    move(live, failed)
                if original and inode(backup) == original:
                    idle(live, preserve_servers=True)
                    move(backup, live)
                require(inode(live) == original, "Destination conflict")
                move(pending, history)
                print(f"Restored prior state. Diagnostic files in {history}", file=sys.stderr)
            except BaseException as error:
                print(
                    f"Recovery needed ({error}). Inspect {live}, {failed}, {new}. "
                    f"Restore {backup} only to a missing live path after quitting Matte. See README.",
                    file=sys.stderr,
                )
        raise
    finally:
        if not swapping:
            if new.is_dir() and not new.is_symlink():
                shutil.rmtree(new)
            (pending / "transaction.json").unlink(missing_ok=True)
            pending.rmdir()
    print(f"Installed {short} ({build}), MCP verified at {live}")
    if original:
        print("Previous app:", history / backup.name)


def digest(path):
    return run("/usr/bin/shasum", "-a", "256", path).split()[0]


def metadata(tag=None):
    if tag:
        require(tag.startswith("v"), "Use vX.Y.Z")
        version(tag[1:])
    endpoint = "tags/" + tag if tag else "latest"
    release = json.loads(run("gh", "api", "--hostname", "github.com", f"repos/{REPO}/releases/{endpoint}"))
    resolved = release["tag_name"]
    require(
        release["draft"] is False
        and release["prerelease"] is False
        and resolved.startswith("v")
        and (not tag or resolved == tag),
        "Unexpected release",
    )
    version(resolved[1:])
    name = f"Matte-{resolved[1:]}.zip"
    assets = [a for a in release["assets"] if a["name"] == name]
    require(len(assets) == 1, f"Expected one {name}")
    asset = assets[0]
    require(
        asset["state"] == "uploaded"
        and asset["size"] > 0
        and re.fullmatch("sha256:[0-9a-f]{64}", asset.get("digest") or ""),
        "Missing upload or SHA-256",
    )
    return resolved, name, asset["digest"][7:], asset["size"], asset["id"], release["id"]


def update(parent, tag, checksum, check):
    release = metadata(tag)
    resolved, name, sha, size, _, _ = release
    live = parent / "Matte.app"
    installed = identity(live) if inode(live) else None
    print(f"Installed: {installed or 'absent'}  GitHub: {resolved}  SHA-256: {sha}")
    if check:
        return
    if not checksum:
        checksum = input("Paste SHA-256 from the publishing Mac: ").strip()
    require(checksum == sha, "Builder checksum differs from release")
    with tempfile.TemporaryDirectory() as folder:
        archive = Path(folder) / name
        run(
            "gh",
            "release",
            "download",
            resolved,
            "--repo",
            "github.com/" + REPO,
            "--pattern",
            name,
            "--dir",
            folder,
        )
        require(archive.stat().st_size == size and digest(archive) == sha, "ZIP size or SHA-256 mismatch")
        require(metadata(resolved) == release, "Release changed during download")
        install(parent, unpack(archive, Path(folder)), resolved[1:], explicit=bool(tag))


def git(*args):
    return run("git", *args, cwd=ROOT)


def release(parent, short):
    version(short)
    tag = "v" + short
    require(
        git("branch", "--show-current") == "main" and not git("status", "--porcelain"),
        "Release from clean main",
    )
    git("fetch", "origin", "main", "--tags", "--quiet")
    commit = git("rev-parse", "HEAD")
    require(
        commit == git("rev-parse", "origin/main")
        and git("ls-remote", "https://github.com/" + REPO + ".git", "refs/heads/main").split()[0] == commit,
        "Push main first",
    )
    require(not git("tag", "--list", tag), f"{tag} exists. Choose an unused three-part version.")
    build = build_number(git("rev-list", "--count", commit))
    dest = ROOT / "build"
    dest.mkdir(exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix=tag + "-", dir=dest))
    archive = out / f"Matte-{short}.zip"
    print(f"Building {commit} in {out}", flush=True)
    # Keep build/Matte.app available to development sessions.
    with tempfile.TemporaryDirectory() as folder:
        tree = Path(folder)
        subprocess.run(
            ["/usr/bin/tar", "-xf", "-", "-C", tree],
            check=True,
            input=subprocess.check_output(["git", "archive", commit], cwd=ROOT),
        )
        subprocess.run(
            [tree / "scripts/build-app.sh"],
            check=True,
            env=dict(os.environ, SB_VERSION=short, SB_BUILD=build, SB_CONFIG="release"),
        )
        app = tree / "build/Matte.app"
        verify(app, short, build)
        run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", app, archive)
        sha = digest(archive)
        record = f"{commit} {tag} build {build} SHA-256 {sha}"
        print(record, flush=True)
        (out / "release.txt").write_text(record + "\n")
        candidate = unpack(archive, tree / "test")
        verify(candidate, short, build)

        def publish():
            require(
                not git("ls-remote", "https://github.com/" + REPO + ".git", "refs/tags/" + tag),
                "Tag appeared during build",
            )
            try:
                run(
                    "gh",
                    "release",
                    "create",
                    tag,
                    archive,
                    "--repo",
                    "github.com/" + REPO,
                    "--target",
                    commit,
                    "--title",
                    "Matte " + short,
                    "--generate-notes",
                )
                require(metadata(tag)[2:4] == (sha, archive.stat().st_size), "Published ZIP mismatch")
                require(
                    git("ls-remote", "https://github.com/" + REPO + ".git", "refs/tags/" + tag).split()[0]
                    == commit,
                    "Published tag mismatch",
                )
            except BaseException:
                print(
                    f"Publication unconfirmed. Inspect {tag} before retrying. Local app unchanged.",
                    file=sys.stderr,
                )
                raise
            print(
                f"Published {tag}. Other Mac or local retry after install failure:\n"
                f"./scripts/update-matte.sh {tag} --sha256 {sha}",
                flush=True,
            )

        install(parent, candidate, short, build, publish)


def interrupted(number, frame):
    raise SystemExit(128 + number)


def main():
    for sig in (signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, interrupted)
    parent = Path("/Applications")
    if sys.argv[1] == "guard":
        _, _, short, build, path = sys.argv
        version(short)
        build_number(build)
        require(not Path(path).is_symlink(), "Refusing linked build output")
        idle(Path(path))
        return
    parser = argparse.ArgumentParser()
    parser.add_argument("version", nargs="?")
    if sys.argv[1] == "release":
        value = parser.parse_args(sys.argv[2:]).version
        release(parent, value.removeprefix("v") if value else datetime.date.today().strftime("%Y.%m.%d"))
    else:
        parser.add_argument("--check", action="store_true")
        parser.add_argument("--sha256")
        args = parser.parse_args(sys.argv[2:])
        update(parent, args.version, args.sha256, args.check)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"Matte failed: {error}", file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr, file=sys.stderr)
        sys.exit(1)
