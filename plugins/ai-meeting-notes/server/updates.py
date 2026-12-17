"""Opt-in macOS updates. The foreground launcher owns consent, never the MCP server.

Install only a whole, notarized app signed by the same Apple developer as the
running launcher. Meeting data, permissions and the installed plugin are not
installer payloads. Installation never invokes a shell, sudo, or a package script.
"""
from __future__ import annotations

import contextlib
import ctypes
import dataclasses
import fcntl
import functools
import http.client
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import select
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata
from urllib.parse import urlsplit
import zipfile
import zlib

if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from core import MeetingError, ROOT, Store, alive, digest, now, read_json, write_json
from storage import ensure_idle

APP = "AI Meeting Notes.app"
HELPER = Path("Contents/Helpers/MeetingRecorder.app")
RUNTIME = Path("Contents/Resources/MeetingRuntime")
LAUNCHER_ID = "com.johnhernandez.ai-meeting-notes.launcher"
RECORDER_ID = "com.johnhernandez.ai-meeting-notes.recorder"
LAUNCHER = Path("Contents/MacOS/MeetingNotesLauncher")
RECORDER = HELPER / "Contents/MacOS/MeetingRecorder"
REPO = "MrBlaze57/ai-meeting-notes"
LATEST = "https://api.github.com/repos/" + REPO + "/releases/latest"
CDN = {"release-assets.githubusercontent.com", "objects.githubusercontent.com"}
MAX_DOWNLOAD = 128 * 1024 * 1024
MAX_CONTENTS = 512 * 1024 * 1024
MAX_ENTRIES = 3000
CHUNK = 256 * 1024


@dataclasses.dataclass(frozen=True)
class Identity:
    version: str
    team: str
    arch: str


@dataclasses.dataclass(frozen=True)
class Release:
    version: str
    url: str
    size: int
    sha256: str


def version_key(value):
    if not isinstance(value, str) or not re.fullmatch(r"(?:0|[1-9]\d{0,5})(?:\.(?:0|[1-9]\d{0,5})){2}", value, re.ASCII):
        raise MeetingError("Expected a stable release version such as 1.2.3.")
    return tuple(int(part) for part in value.split("."))


def asset_name(version, arch):
    version_key(version)
    if arch not in ("arm64", "x86_64"):
        raise MeetingError("Unsupported Mac architecture.")
    return f"ai-meeting-notes-{version}-{arch}-unified.zip"


def _tool(*args):
    # Always use the macOS tools. Do not inherit an alternate PATH or developer
    # directory for security checks. Keep diagnostics out of the UI response.
    try:
        return subprocess.run([str(arg) for arg in args], check=True, capture_output=True,
                              stdin=subprocess.DEVNULL, timeout=90,
                              env={"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "HOME": str(Path.home())})
    except (OSError, subprocess.SubprocessError) as exc:
        raise MeetingError("The app did not pass " + Path(args[0]).name + " validation. Nothing was installed.") from exc


def _app():
    app = ROOT.parents[2]
    if sys.platform != "darwin" or ROOT != app / RUNTIME or app not in (
            Path("/Applications") / APP, Path.home() / "Applications" / APP) or app.resolve() != app:
        raise MeetingError("Use the signed AI Meeting Notes app in Applications to update or roll back.")
    return app


def _os_key(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{1,3}(\.[0-9]{1,3}){0,2}", value):
        raise MeetingError("Could not verify the required macOS version.")
    parts = tuple(map(int, value.split(".")))
    return parts + (0,) * (3 - len(parts))


def _check_binary(bundle, identifier, executable, team):
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    version_key(version)
    if (info.get("CFBundleIdentifier") != identifier or info.get("CFBundlePackageType") != "APPL"
            or info.get("CFBundleExecutable") != executable or not os.access(bundle / "Contents/MacOS" / executable, os.X_OK)
            or (identifier == RECORDER_ID and info.get("LSUIElement") is not True)):
        raise MeetingError("The launcher or recorder does not have the expected bundle identity.")
    if _os_key(info["LSMinimumSystemVersion"]) > _os_key(platform.mac_ver()[0]):
        raise MeetingError("This update requires a newer version of macOS.")
    details = _tool("/usr/bin/codesign", "--display", "--verbose=4", bundle).stderr.decode("utf-8", "replace")
    match = re.search(r"^TeamIdentifier=([A-Z0-9]{10})$", details, re.M)
    if (not match or not re.search(r"^Authority=Developer ID Application:", details, re.M)
            or not re.search(r"^Timestamp=.+", details, re.M)
            or not re.search(r"^CodeDirectory .*flags=.*\bruntime\b", details, re.M)):
        raise MeetingError("Updates require a timestamped Developer ID release. Local builds cannot install updates.")
    if team and team != match[1]:
        raise MeetingError("The app was signed by a different Apple developer.")
    team = match[1]
    requirement = (f'anchor apple generic and identifier "{identifier}" and certificate leaf[subject.OU] = "{team}" '
                   'and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
                   'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    _tool("/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures", "-R=" + requirement, bundle)
    raw = _tool("/usr/bin/codesign", "--display", "--entitlements", "-", bundle).stdout
    entitlements = plistlib.loads(raw) if raw.strip() else {}
    forbidden = ("get-task-allow", "cs.disable-library-validation", "cs.allow-dyld-environment-variables",
                 "cs.allow-unsigned-executable-memory", "cs.allow-jit")
    if (any(entitlements.get("com.apple.security." + name) for name in forbidden)
            or (identifier == RECORDER_ID and entitlements.get("com.apple.security.device.audio-input") is not True)):
        raise MeetingError("The release has unsafe debugging permissions or lacks microphone access.")
    arch = _tool("/usr/bin/lipo", "-archs", bundle / "Contents/MacOS" / executable).stdout.decode().split()
    if arch != [platform.machine()]:
        raise MeetingError("The download is for a different Mac architecture.")
    return Identity(version, team, arch[0])


def verify(app, team=None, version=None, *, notarized=True):
    """Check both signatures, identifiers, architectures and the sealed runtime."""
    if app.name != APP or app.is_symlink() or not app.is_dir():
        raise MeetingError("Invalid app bundle.")
    for path in app.rglob("*"):
        if path.is_symlink() or not (path.is_file() or path.is_dir()) or (path.is_file() and path.stat().st_nlink != 1):
            raise MeetingError("The app contains a link or unexpected file.")
    try:
        current = _check_binary(app, LAUNCHER_ID, LAUNCHER.name, team)
        helper = _check_binary(app / HELPER, RECORDER_ID, RECORDER.name, current.team)
        manifest = json.loads((app / RUNTIME / "plugin.json").read_text(encoding="utf-8"))
        if (current != helper or manifest.get("version") != current.version or
                (version is not None and version != current.version)):
            raise MeetingError("Release, app, recorder and runtime versions must match.")
        if any(not (app / RUNTIME / "server" / name).is_file() for name in (
                "main.py", "core.py", "updates.py", "control.py", "storage.py", "worker.py")):
            raise MeetingError("The sealed meeting runtime is incomplete.")
        if notarized:
            _tool("/usr/bin/xcrun", "stapler", "validate", app)
            assessment = _tool("/usr/sbin/spctl", "--assess", "--type", "execute", "--verbose=4", app)
            if b"source=Notarized Developer ID" not in assessment.stderr.splitlines():
                raise MeetingError("Gatekeeper did not confirm a notarized Developer ID release.")
        return current
    except (OSError, ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException) as exc:
        raise MeetingError("The release metadata is invalid or incomplete.") from exc


def pack(app, archive):
    """Bundle only regular files. No extended attributes, symlinks or installer scripts."""
    with zipfile.ZipFile(archive, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as output:
        for item in sorted(app.rglob("*")):
            if item.is_symlink() or not (item.is_file() or item.is_dir()):
                raise MeetingError("Refusing a linked or nonregular release file.")
            if item.is_file():
                output.write(item, arcname=str(item.relative_to(app.parent)))
    if archive.stat().st_size > MAX_DOWNLOAD:
        raise MeetingError("The release exceeds the supported app size.")


def _entries(source):
    entries = source.infolist()
    if not entries or len(entries) > MAX_ENTRIES or sum(item.file_size for item in entries) > MAX_CONTENTS:
        raise MeetingError("Empty or oversized release archive.")
    seen = set()
    for item in entries:
        raw = item.orig_filename
        parts = raw.rstrip("/").split("/")
        mode = item.external_attr >> 16
        if (item.filename != raw or not parts or parts[0] != APP or len(parts) > 20
                or any(part in ("", ".", "..") for part in parts)
                or any(c in raw for c in ("\\", ":", "\0", "//")) or any(ord(c) < 32 for c in raw)
                or len(raw.encode("utf-8")) > 1024 or item.file_size > MAX_DOWNLOAD or item.flag_bits & 1
                or item.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                or mode & 0o7000 or item.create_system != 3
                or (item.is_dir() and item.file_size)
                or not (stat.S_ISDIR(mode) if item.is_dir() else stat.S_ISREG(mode))):
            raise MeetingError("The archive contains unsafe paths, links or file types.")
        path = Path(*parts)
        if any(part.casefold().endswith(".app") and Path(*parts[1:i + 1]) != HELPER
               for i, part in enumerate(parts) if i):
            raise MeetingError("Unexpected nested application in the release.")
        if not item.is_dir() and mode & 0o111 and path.relative_to(APP) not in (LAUNCHER, RECORDER):
            raise MeetingError("Unexpected executable in the release archive.")
        key = unicodedata.normalize("NFC", str(path)).casefold()
        if key in seen:
            raise MeetingError("The archive contains duplicate files.")
        seen.add(key)
        yield item, path


def unpack(archive, directory):
    """Require a new private extraction directory. Never call extractall or ditto on a download."""
    if archive.is_symlink() or not archive.is_file() or archive.stat().st_size > MAX_DOWNLOAD:
        raise MeetingError("Invalid update archive.")
    directory.mkdir(mode=0o700)
    try:
        with zipfile.ZipFile(archive) as source:
            entries = list(_entries(source))
            for item, name in entries:
                target = directory / name
                if item.is_dir():
                    target.mkdir(parents=True, exist_ok=True)
                    continue
                target.parent.mkdir(parents=True, exist_ok=True)
                with source.open(item) as content, target.open("xb") as output:
                    shutil.copyfileobj(content, output, length=CHUNK)
                if target.stat().st_size != item.file_size:
                    raise MeetingError("Incomplete update archive.")
                target.chmod(0o755 if name.relative_to(APP) in (LAUNCHER, RECORDER) else 0o644)
    except (zipfile.BadZipFile, EOFError, RuntimeError, OSError, ValueError, NotImplementedError, zlib.error) as exc:
        raise MeetingError("The release archive is incomplete or damaged.") from exc
    return directory / APP


def _fetch(url, limit, consume, *, metadata=False):
    # Never follow arbitrary URLs from GitHub JSON. Only the single release URL
    # constructed below may redirect to GitHub's HTTPS release asset hosts.
    deadline = time.monotonic() + 180
    for index in range(4):
        parsed = urlsplit(url)
        allowed = {"api.github.com"} if metadata else ({"github.com"} if index == 0 else CDN)
        if parsed.scheme != "https" or parsed.netloc not in allowed or parsed.fragment:
            raise MeetingError("Refused an unexpected update host.")
        connection = http.client.HTTPSConnection(parsed.netloc, timeout=20)
        try:
            resource = parsed.path + ("?" + parsed.query if parsed.query else "")
            connection.request("GET", resource, headers={"User-Agent": "AI-Meeting-Notes-Updater",
                "Accept": "application/vnd.github+json" if metadata else "application/octet-stream"})
            with connection.getresponse() as response:
                if not metadata and response.status in (301, 302, 303, 307, 308):
                    url = response.getheader("Location", "")
                    continue
                if response.status != 200:
                    raise MeetingError(f"GitHub returned HTTP {response.status}. No update was installed.")
                total = 0
                while True:
                    block = response.read(min(CHUNK, limit + 1 - total))
                    if not block:
                        return
                    total += len(block)
                    if total > limit or time.monotonic() > deadline:
                        raise MeetingError("The download is too large or timed out.")
                    consume(block)
        except (OSError, http.client.HTTPException) as exc:
            raise MeetingError("Couldn’t reach the official GitHub release. Try again later.") from exc
        finally:
            connection.close()
    raise MeetingError("Too many update redirects.")


def latest(identity):
    raw = bytearray()
    _fetch(LATEST, 1024 * 1024, raw.extend, metadata=True)
    data = json.loads(raw)
    tag = data.get("tag_name") if isinstance(data, dict) else None
    if not isinstance(tag, str) or data.get("draft") is not False or data.get("prerelease") is not False:
        raise MeetingError("No stable release is available.")
    version = tag.removeprefix("v")
    if version_key(version) <= version_key(identity.version):
        return None
    name = asset_name(version, identity.arch)
    url = f"https://github.com/{REPO}/releases/download/{tag}/{name}"
    if not isinstance(data.get("assets"), list):
        raise MeetingError("The release has no downloadable assets.")
    items = [item for item in data["assets"] if isinstance(item, dict) and item.get("name") == name]
    if len(items) != 1:
        raise MeetingError("No matching unified Mac app exists in the latest release.")
    asset = items[0]
    checksum = asset.get("digest")
    if (asset.get("browser_download_url") != url or asset.get("state") != "uploaded"
            or type(asset.get("size")) is not int or not 0 < asset["size"] <= MAX_DOWNLOAD
            or not isinstance(checksum, str) or not re.fullmatch(r"sha256:[a-f0-9]{64}", checksum)):
        raise MeetingError("The release does not have a valid GitHub asset, size and SHA-256 digest.")
    return Release(version, url, asset["size"], checksum[7:])


def download(release, target):
    with target.open("xb") as stream:
        _fetch(release.url, release.size, stream.write)
    if target.stat().st_size != release.size or digest(target) != release.sha256:
        raise MeetingError("The downloaded bytes do not match GitHub’s SHA-256 digest.")


def _state():
    root = Path.home() / "Library/Application Support/AI Meeting Notes/Updates"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    if (root.resolve() != root or root.stat().st_uid != os.getuid() or root.stat().st_mode & 0o077):
        raise MeetingError("The app update folder must be private to your Mac account.")
    return root


@contextlib.contextmanager
def _exclusive(root):
    descriptor = os.open(root / ".lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise MeetingError("Another app update is already in progress.") from exc
        yield
    finally:
        os.close(descriptor)


@functools.lru_cache(maxsize=1)
def _libproc():
    return ctypes.CDLL("/usr/lib/libproc.dylib")


def _process_path(pid):
    if type(pid) is not int or not 1 < pid < 2 ** 31:
        return None
    buffer = ctypes.create_string_buffer(4096)
    if _libproc().proc_pidpath(pid, buffer, len(buffer)) > 0:
        return Path(os.fsdecode(buffer.value))
    return None


def _in_use(app, except_pid=None):
    # Check only executable paths for our user. Never read command lines or
    # send any signals to a meeting, watcher, progress window, or launcher.
    pids = (ctypes.c_int * 32768)()
    count = _libproc().proc_listpids(4, os.getuid(), pids, ctypes.sizeof(pids))  # PROC_UID_ONLY
    if count <= 0 or count >= ctypes.sizeof(pids):
        raise MeetingError("Could not verify that the app is idle.")
    targets = {app / RECORDER, app / LAUNCHER}
    return any(pid != except_pid and _process_path(pid) in targets for pid in pids[:count // ctypes.sizeof(ctypes.c_int)])


def _idle(store, app, except_pid=None):
    ensure_idle(store)
    if _in_use(app, except_pid):
        raise MeetingError("Close recording checks, recording progress and other recorder windows before updating.")


def _swap(left, right):
    # Darwin renamex_np(RENAME_SWAP) either exchanges both directory entries
    # or changes neither. Both are on the same volume. Never unlink the app.
    rename = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(left), os.fsencode(right), 0x00000002) != 0:
        raise MeetingError("macOS could not atomically replace the app. Check Applications folder permissions.")


def _launch(app):
    try:
        subprocess.run(["/usr/bin/open", str(app)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=15, check=True)
    except (OSError, subprocess.SubprocessError) as exc:
        raise MeetingError("macOS couldn’t launch the app.") from exc


def _launch_and_check(store, app, old_pid):
    _launch(app)
    signal = store.home / "launcher-ready"
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        try:
            if not signal.is_symlink() and signal.is_file() and signal.stat().st_size <= 16:
                pid = int(signal.read_text(encoding="ascii").strip())
                if pid != old_pid and _process_path(pid) == app / LAUNCHER:
                    time.sleep(2)
                    if _process_path(pid) == app / LAUNCHER:
                        return
        except (ValueError, OSError):
            pass
        time.sleep(0.25)
    raise MeetingError("The new launcher did not confirm a working window.")


def _stage(app, state, staging, identity, operation, requested_version):
    rollback = operation == "rollback"
    if rollback:
        source = state / "previous.zip"
        if not source.is_file() or source.is_symlink():
            raise MeetingError("No verified previous app is available yet.")
        version = None
    else:
        release = latest(identity)
        if release is None or release.version != requested_version:
            raise MeetingError("The release changed. Check for updates again.")
        version = release.version
        source = staging / "candidate.zip"
        download(release, source)
    candidate = unpack(source, staging / "candidate")
    target = verify(candidate, identity.team, version)
    if rollback and version_key(target.version) >= version_key(identity.version):
        raise MeetingError("There is no older verified release available to restore.")
    return candidate, target


def _record(state, message, skip=None):
    write_json(state / "status.json", {"message": message, "skipVersion": skip, "at": now()})


def _activate(store, app, candidate, old, new, pid, state, backup, rollback):
    """Called after the previous launcher exits. Never replace a busy app."""
    # Do not block the meeting store on the OS trust checks. Recheck idle
    # under the lock immediately before the atomic operation.
    verify(app, old.team, old.version)
    verify(candidate, old.team, new.version)
    with store.lock():
        _idle(store, app)
        # Keep the known-good rollback archive when reverting a bad release.
        prior = state / "previous.zip"
        saved = backup.parent / "earlier.zip"
        if not rollback:
            if prior.is_symlink():
                raise MeetingError("Unexpected link in the private update folder.")
            if prior.exists():
                os.link(prior, saved, follow_symlinks=False)
            os.replace(backup, prior)
        try:
            _swap(app, candidate)
        except (OSError, MeetingError):
            if saved.is_file():
                os.replace(saved, prior)
            raise
    try:
        verify(app, old.team, new.version)
        _launch_and_check(store, app, pid)
    except (MeetingError, OSError):
        # If an unresponsive app remains open, or a meeting began on first
        # launch, never force-quit it or exchange code under a live process.
        verify(candidate, old.team, old.version)
        with store.lock():
            _idle(store, app)
            _swap(app, candidate)
        _record(state, f"Restored {old.version} after {new.version} failed to start.", new.version)
        _launch_and_check(store, app, pid)
        return
    _record(state, ("Restored " if rollback else "Installed ") + new.version + ".", old.version if rollback else None)


def _install(store, operation, version, pid, ready):
    app = _app()
    if operation not in ("installUpdate", "rollback") or _process_path(pid) != app / LAUNCHER:
        raise MeetingError("Start the update from AI Meeting Notes Settings.")
    if not os.access(app.parent, os.W_OK):
        raise MeetingError("This account can’t write to the Applications folder. Update the app manually.")
    state = _state()
    with _exclusive(state), tempfile.TemporaryDirectory(prefix=".meeting-update-", dir=app.parent) as tmp, \
            tempfile.TemporaryDirectory(prefix=".previous-", dir=state) as save:
        _idle(store, app, pid)
        old = verify(app)
        staging = Path(tmp)
        candidate, new = _stage(app, state, staging, old, operation, version)
        rollback = operation == "rollback"
        backup = Path(save) / "previous.zip"
        if not rollback:
            pack(app, backup)
            verify(unpack(backup, staging / "backup-check"), old.team, old.version)
        _idle(store, app, pid)
        if _process_path(pid) != app / LAUNCHER:
            raise MeetingError("The launcher exited while the app was being verified.")
        ready({"updateMessage": f"Verified {new.version}. Restarting AI Meeting Notes…", "restart": True})
        deadline = time.monotonic() + 45
        while alive(pid):
            if time.monotonic() >= deadline:
                raise MeetingError("The launcher is still open. The update was deferred.")
            time.sleep(0.25)
        try:
            _activate(store, app, candidate, old, new, pid, state, backup, rollback)
        except (MeetingError, OSError):
            # No replacement if activity began while the launcher was closing.
            # Leave a verified backup available for manual recovery.
            running = verify(app, old.team)
            if running.version == old.version:
                _record(state, "Update deferred. Check that the app is idle, then try again.")
            else:
                _record(state, "Startup wasn’t confirmed. Check Settings and the previous version.", running.version)
            if not _in_use(app):
                _launch(app)
            raise


def _spawn(store, operation, version, pid):
    # The signed app's existing Python module runs out of process. It verifies
    # and stages the candidate, replies once, waits for the launcher to quit,
    # then performs the swap and startup check. Never execute downloaded code
    # until the candidate is the verified app in Applications.
    process = subprocess.Popen([sys.executable, "-I", "-B", str(Path(__file__).resolve()), "--apply"],
                               cwd=_state(), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               start_new_session=True, text=True, encoding="utf-8")
    with process.stdin as channel:
        json.dump(dict(home=str(store.home), operation=operation, version=version, pid=pid), channel)
    with process.stdout as channel:
        if not select.select([channel], [], [], 360)[0]:
            raise MeetingError("The update helper timed out. The launcher will stay open.")
        line = channel.readline(4096)
    if not line:
        raise MeetingError("The update helper exited before verification completed.")
    result = json.loads(line)
    if result.get("restart") is not True:
        raise MeetingError(result.get("error", "The update was deferred."))
    return result


def request(store, operation, data):
    """Private control.py interface. Settings decides whether to opt in."""
    if operation == "checkUpdate":
        identity = verify(_app())
        release = latest(identity)
        last = read_json(_state() / "status.json", {})
        if release is None:
            if last.get("skipVersion") == identity.version:
                return {"updateMessage": last["message"]}
            return {"updateMessage": f"Version {identity.version} is current."}
        if release.version == last.get("skipVersion"):
            return {"updateMessage": last.get("message", "Update deferred.") +
                    f" Automatic updates are paused for {release.version}."}
        return {"updateMessage": f"Version {release.version} is available. Installation verifies the downloaded app.",
                "availableVersion": release.version}
    pid = data.get("pid")
    if operation not in ("installUpdate", "rollback") or type(pid) is not int or pid != os.getppid():
        raise MeetingError("Only the running launcher can request an installation.")
    return _spawn(store, operation, data.get("version"), pid)


def _worker():
    replied = False

    def ready(response):
        nonlocal replied
        print(json.dumps(response, allow_nan=False), flush=True)
        replied = True

    try:
        if sys.argv[1:] != ["--apply"] or os.environ.get("MEETING_NOTES_AUTOMATION_ID"):
            raise MeetingError("Start updates from AI Meeting Notes Settings.")
        _app()
        data = json.load(sys.stdin)
        _install(Store(data["home"]), data["operation"], data.get("version"), data["pid"], ready)
    except (MeetingError, OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as exc:
        if not replied:
            ready({"error": str(exc) if isinstance(exc, MeetingError) else "The update could not be verified or staged."})
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(_worker())
