"""Optional encrypted cache and opt-in retention for verified local audio."""
from __future__ import annotations

import datetime as dt
import os
from pathlib import Path
import re
import shutil
import subprocess
import uuid

from core import ACTIVE, MeetingError, Store, confirmed_page, digest, now, read_json, write_json
from insights import folders, local
from preferences import get, pending_review


def ensure_idle(store, detector=True):
    if detector and store.detection_status().get("state") in ("watching", "needs_accessibility", "starting"):
        raise MeetingError("Turn off meeting detection and wait for it to stop before continuing.")
    for folder in folders(store):
        if store.recorder(folder)["state"] in ACTIVE or any(
                store.job(folder, phase)["state"] in ("queued", "running") for phase in ("transcribe", "prepare", "finish")):
            raise MeetingError("Wait for capture and meeting processing to finish.")


class Vault:
    """Use the same logical cache path so old attachment paths remain valid after switching."""
    def __init__(self, home):
        self.home = Path(home).expanduser().absolute()
        self.root = self.home.parent / ("." + self.home.name + "-vault")
        self.mount = self.root / "volume"
        self.image = self.root / "Meetings.sparsebundle"
        self.target = self.mount / "cache"

    @property
    def enabled(self):
        return self.home.is_symlink() and Path(os.readlink(self.home)) == self.target

    @property
    def mounted(self):
        return self.mount.is_mount() and not self.mount.is_symlink()

    def status(self):
        return "unlocked" if self.enabled and self.mounted else "locked" if self.enabled else "off"

    @staticmethod
    def hdiutil(arguments, password=None):
        try:
            subprocess.run(["/usr/bin/hdiutil", *arguments], check=True,
                           input=(password + "\0").encode() if password is not None else None,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=240)
        except (OSError, subprocess.SubprocessError) as exc:
            raise MeetingError("The encrypted volume could not be opened or closed. Check your passphrase, available space and open files.") from exc

    def attach(self, password):
        if self.root.is_symlink() or self.image.is_symlink() or self.mount.is_symlink() or self.mounted:
            raise MeetingError("Check the vault location before unlocking.")
        self.mount.mkdir(mode=0o700, exist_ok=True)
        if any(self.mount.iterdir()):
            raise MeetingError("The vault mount point is not empty.")
        self.hdiutil(["attach", "-stdinpass", "-nobrowse", "-noautoopen", "-mountpoint", str(self.mount),
                      str(self.image)], password)
        if not self.mounted:
            raise MeetingError("The encrypted volume is unavailable.")

    def unlock(self, password):
        if not self.enabled or self.mounted:
            raise MeetingError("Refresh the vault status first.")
        self.attach(password)
        if not self.target.is_dir() or self.target.is_symlink() or not (self.target / ".vault-id").is_file():
            self.hdiutil(["detach", str(self.mount)])
            raise MeetingError("The encrypted cache is incomplete.")

    def lock(self):
        if not self.enabled or not self.mounted:
            raise MeetingError("This vault is not open.")
        store = Store(self.home)
        ensure_idle(store)
        # A busy volume must fail to detach. Never force-close readers, workers or recordings.
        self.hdiutil(["detach", str(self.mount)])

    def create(self, password):
        if not isinstance(password, str) or len(password) < 12 or len(password.encode()) > 255 or "\0" in password:
            raise MeetingError("Use a vault passphrase of at least 12 characters, up to 255 bytes.")
        if self.home.is_symlink() or self.root.exists() or self.root.is_symlink():
            raise MeetingError("A vault or link already exists. Inspect the storage location before trying again.")
        store = Store(self.home)
        backup = self.home.parent / (self.home.name + "-before-encryption-" + uuid.uuid4().hex[:8])
        with store.lock():
            ensure_idle(store)
            self.root.mkdir(mode=0o700)
            self.hdiutil(["create", "-type", "SPARSEBUNDLE", "-size", "256g", "-fs", "APFS", "-nospotlight",
                          "-volname", "Meeting Cache", "-encryption", "AES-256", "-stdinpass", str(self.image)], password)
            self.attach(password)
            try:
                if any(p.is_symlink() or not (p.is_file() or p.is_dir()) for p in self.home.rglob("*")):
                    raise MeetingError("Check the cache for links or nonregular files before migration.")
                shutil.copytree(self.home, self.target, symlinks=True)
                self.target.chmod(0o700)
                self.verify_copy()
                write_json(self.target / ".vault-id", {"created": now(), "id": uuid.uuid4().hex})
                ensure_idle(store)
                # Preserve the original until its owner has verified the copy and backed up the passphrase.
                self.home.rename(backup)
                try:
                    self.home.symlink_to(self.target, target_is_directory=True)
                except BaseException:
                    backup.rename(self.home)
                    raise
                return str(backup)
            except BaseException:
                self.hdiutil(["detach", str(self.mount)])
                raise

    def verify_copy(self):
        for item in self.home.rglob("*"):
            other = self.target / item.relative_to(self.home)
            if item.is_symlink() or other.is_symlink() or (item.is_file() and
                    (not other.is_file() or item.stat().st_size != other.stat().st_size or digest(item) != digest(other))):
                raise MeetingError("The original cache changed. Kept the original location in use.")


def candidates(store, folder, days, today):
    pub = local(folder, "publication.json")
    if days <= 0 or not confirmed_page(pub, store.configuration().get("meetings_page_id")) \
            or not pub.get("checked_at") or not pub.get("completed_at") or pending_review(store, folder):
        return []
    finished = dt.datetime.fromisoformat(pub["completed_at"])
    checked = dt.datetime.fromisoformat(pub["checked_at"])
    if (today - finished).days < days or not dt.timedelta() <= today - checked <= dt.timedelta(days=1) \
            or checked < finished + dt.timedelta(days=days):
        return []
    if store.recorder(folder)["state"] not in ("stopped", "not_recorded") or store.job(folder, "finish")["state"] != "complete":
        return []
    manifest = local(folder, "publication-manifest.json")
    from space_reader import assets
    if not any(a["kind"] == "recording" for a in assets(pub, manifest)):
        return []
    for name in ("notes", "transcript"):
        revision = local(folder, name + ".json").get("revision")
        if not revision or not (revision == pub.get(name + "_revision") == manifest.get(name + "_revision")):
            return []
    items = [folder / file for file in ("system.caf", "microphone.caf", "audio.wav", "audio-pending.wav")]
    source = local(folder, "source.json").get("file", "")
    if re.fullmatch(r"source\.(?:wav|m4a|mp3|mp4|aac|flac|aiff|ogg|webm|caf)", source):
        items.append(folder / source)
    for path in (folder / "uploads").glob("*/recording-part-*.mp3"):
        if re.fullmatch(r"[a-f0-9]{16}", path.parent.name):
            items.append(path)
    return [p for p in items if p.is_file() and not p.is_symlink() and p.resolve().parent.is_relative_to(folder.resolve())
            and not any((folder / d).is_symlink() for d in p.relative_to(folder).parents)]


def prune(store, today=None):
    report = dict(files=0, bytes=0, skipped=0)
    days = get(store)["retentionDays"]
    if not days:
        return report
    with store.lock():
        if get(store)["retentionDays"] != days:
            return report
        ensure_idle(store, detector=False)
        for folder in folders(store):
            try:
                items = candidates(store, folder, days, today or dt.datetime.now(dt.timezone.utc))
                if items:
                    write_json(folder / ".media-expired.json", {"days": days, "removed_at": now()})
                for item in items:
                    size = item.stat().st_size
                    item.unlink()
                    report["bytes"] += size
                    report["files"] += 1
            except (OSError, MeetingError, ValueError, KeyError, TypeError):
                report["skipped"] += 1
    return report
