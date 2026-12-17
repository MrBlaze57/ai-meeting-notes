"""Opt-in Files exchange v1. Treat every incoming file, name and receipt as untrusted."""
from __future__ import annotations

import contextlib
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import tempfile
import uuid

from core import MeetingError, confirmed_page, now, read_json, write_json
from insights import current, folders, local
from preferences import get, pending_review

ID = re.compile(r"[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}")
AUDIO = re.compile(r"audio\.(?:m4a|wav|mp3|aac|caf|aiff|flac)")
LIMIT = 2 * 1024 ** 3
RESULT_LIMIT = 24 * 1024 ** 2


@contextlib.contextmanager
def directory(name, parent=None):
    fd = os.open(name, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


@contextlib.contextmanager
def regular(parent, name, limit):
    descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    with os.fdopen(descriptor, "rb") as stream:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= limit:
            raise MeetingError("Unexpected file size or type in the private exchange.")
        yield stream


def request(source, key):
    with regular(source, "request.json", 1024 * 1024) as stream:
        data = json.loads(stream.read(1024 * 1024))
    if not isinstance(data, dict) or type(data.get("version")) is not int or data["version"] != 1 \
            or not ID.fullmatch(key) or data.get("id") != key or type(data.get("review", False)) is not bool \
            or not AUDIO.fullmatch(data.get("audio", "")) or type(data.get("bytes")) is not int \
            or not 0 < data["bytes"] <= LIMIT or not re.fullmatch("[a-f0-9]{64}", data.get("sha256", "")) \
            or not isinstance(data.get("title"), str) or not data["title"].strip() or len(data["title"]) > 200 \
            or any(ord(c) < 32 or ord(c) == 127 for c in data["title"]) \
            or not isinstance(data.get("notes", ""), str) or len(data.get("notes", "").encode()) > 128 * 1024:
        raise MeetingError("Invalid phone request.")
    date = dt.datetime.fromisoformat(data["date"].replace("Z", "+00:00"))
    if not date.tzinfo:
        raise MeetingError("The phone date needs a time zone.")
    fingerprint = hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    return data, date.astimezone().date().isoformat(), fingerprint


def ingest(store, source, receipt, data, date):
    # Stage out of the visible library. A crash can't leave a partially imported meeting.
    if shutil.disk_usage(store.home).free < data["bytes"] + 256 * 1024**2:
        raise MeetingError("Free some space on this Mac to import phone recordings.")
    with tempfile.TemporaryDirectory(prefix=".phone-stage-", dir=store.home) as tmp:
        from core import Store
        staging = Store(tmp)
        with regular(source, data["audio"], LIMIT) as incoming:
            name = "source" + Path(data["audio"]).suffix
            staged = Path(tmp) / name
            digest = hashlib.sha256()
            with staged.open("xb") as output:
                size = 0
                for block in iter(lambda: incoming.read(1024*256), b""):
                    size += len(block)
                    if size > data["bytes"]:
                        raise MeetingError("Waiting for a consistent audio transfer.")
                    output.write(block)
                    digest.update(block)
                output.flush()
                os.fsync(output.fileno())
            if size != data["bytes"] or digest.hexdigest() != data["sha256"]:
                raise MeetingError("Waiting for a complete phone audio transfer.")
        with store.lock():
            prefs = get(store)
            if prefs["exchange"] != receipt["exchange"]:
                raise MeetingError("The sync folder changed during import.")
            write_json(staging.home / "preferences.json", prefs)
            folder, meta = staging.create(data["title"], "import", meeting_date=date,
                                          review=prefs["review"] or data.get("review", False))
            staged.rename(folder / name)
            write_json(folder / "source.json", {"file": name, "original_name": data["audio"], "phone": True})
            # Personal phone notes stay separate from generated notes and are never sent as instructions.
            if data.get("notes"):
                write_json(folder / ".library-workspace.json", dict(favorite=False, folder="", tags=[],
                                                                   speakers={}, draft=data["notes"]))
            write_json(folder / ".phone.json", {**receipt, "date": data["date"], "imported_at": now(),
                                               "process": prefs["phoneProcess"], "returns": prefs["phoneReturns"]})
            path = store.home / folder.name
            folder.rename(path)
            return path


def response(store, folder, receipt, prefs):
    result = dict(version=1, id=receipt["id"], sha256=receipt["sha256"], status="imported")
    job = store.job(folder, "finish")
    if job["state"] == "not_started" and receipt["process"] and prefs["phoneProcess"]:
        if not store.configuration().get("meetings_page_id") and not pending_review(store, folder):
            return dict(result, status="error", message="Configure Meetings in Spaces on your Mac.")
        store.finish_meeting(folder.name)
        job = store.job(folder, "finish")
    if job["state"] in ("running", "queued"):
        return dict(result, status="processing")
    pub = local(folder, "publication.json")
    notes, transcript = local(folder, "notes.json"), local(folder, "transcript.json")
    if current(notes, transcript) and pending_review(store, folder):
        return dict(result, status="review", message="Review the draft in Sync Center on your Mac.")
    parent = store.configuration().get("meetings_page_id")
    if confirmed_page(pub, parent) and current(notes, transcript) \
            and pub.get("notes_revision") == notes["revision"] and pub.get("transcript_revision") == transcript["revision"]:
        result.update(status="published", url=pub["page_url"])
        if prefs["phoneReturns"] and receipt["returns"]:
            result["notes"] = store.render_notes(folder)
            result["transcript"] = "\n\n".join(seg["text"] for seg in transcript["segments"])
            if len(encoded(result)) > RESULT_LIMIT:
                result.pop("notes")
                result.pop("transcript")
                result["message"] = "Open the large meeting in Spaces."
    elif job["state"] in ("error", "complete") or pub.get("check_error"):
        result.update(status="error", message="Open Sync Center on your Mac to review this meeting.")
    return result


def encoded(data):
    return json.dumps(data, ensure_ascii=False, sort_keys=True, allow_nan=False).encode("utf-8")


def history(store):
    items = []
    parent = store.configuration().get("meetings_page_id")
    for folder in folders(store):
        try:
            pub = local(folder, "publication.json")
            if not confirmed_page(pub, parent):
                continue
            meta = local(folder, "meeting.json")
            if not isinstance(meta["title"], str) or not 0 < len(meta["title"]) <= 200:
                continue
            dt.date.fromisoformat(meta["meeting_date"])
            if pending_review(store, folder) or local(folder, "notes.json").get("revision") != pub["notes_revision"] \
                    or local(folder, "transcript.json").get("revision") != pub["transcript_revision"]:
                continue
            items.append(dict(title=meta["title"], date=meta["meeting_date"], url=pub["page_url"]))
        except (OSError, ValueError, OverflowError, RecursionError, KeyError, TypeError, AttributeError, MeetingError):
            continue
    items.sort(key=lambda item: (item["date"], item["url"]), reverse=True)
    return dict(version=1, meetings=items[:1000])


def emit(results, data, listing=False):
    name = "history.json" if listing else data["id"] + ".json"
    try:
        with regular(results, name, RESULT_LIMIT) as stream:
            old = json.loads(stream.read(RESULT_LIMIT))
        if listing and (old.get("version") != 1 or "meetings" not in old):
            raise MeetingError("Unexpected existing history file. Choose a dedicated folder.")
        if not listing and (old.get("sha256") != data["sha256"] or old.get("id") != data["id"]):
            raise MeetingError("A phone result conflicts with an existing transfer.")
        if old == data:
            return
    except FileNotFoundError:
        pass
    temp = ".sending-" + uuid.uuid4().hex
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=results)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(encoded(data))
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temp, name, src_dir_fd=results, dst_dir_fd=results)
    finally:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(temp, dir_fd=results)


def sync(store):
    prefs = get(store)
    summary = dict(imported=0, synced=0, waiting=0, errors=[])
    destination = prefs["exchange"]
    if not destination:
        return summary
    if str(Path(destination).resolve()) != destination:
        raise MeetingError("Reconnect the private folder. Its location changed.")
    with (store.home / ".phone-lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise MeetingError("A phone sync is already running.")
        known = {}
        for folder in folders(store):
            try:
                link = local(folder, ".phone.json")
                if link:
                    if link["id"] in known:
                        raise MeetingError("A phone transfer has multiple local receipts. Review the cache before resuming sync.")
                    known[link["id"]] = (folder, link)
            except (OSError, ValueError, KeyError, TypeError, MeetingError):
                raise MeetingError("A local phone receipt is damaged. Check Sync Center before resuming.")
        with directory(destination) as root:
            for sub in ("incoming", "results"):
                with contextlib.suppress(FileExistsError):
                    os.mkdir(sub, mode=0o700, dir_fd=root)
            with directory("incoming", root) as incoming, directory("results", root) as results:
                if prefs["phoneHistory"]:
                    listing = history(store)
                    if get(store) == prefs and len(encoded(listing)) <= 2 * 1024**2:
                        try:
                            emit(results, listing, listing=True)
                        except (OSError, ValueError, TypeError, AttributeError, RecursionError, MeetingError):
                            summary["errors"].append("Check the history file. Incoming recordings will still sync.")
                for key in sorted(os.listdir(incoming)):
                    if not ID.fullmatch(key):
                        continue
                    try:
                        with directory(key, incoming) as source:
                            data, date, fingerprint = request(source, key)
                            identity = dict(id=key, sha256=data["sha256"], exchange=destination,
                                            fingerprint=fingerprint)
                            if key in known:
                                folder, link = known[key]
                                if not all(link.get(k) == v for k, v in identity.items()):
                                    raise MeetingError("A duplicate transfer has changed. The original was preserved.")
                            else:
                                try:
                                    os.stat(key + ".json", dir_fd=results, follow_symlinks=False)
                                except FileNotFoundError:
                                    pass
                                else:
                                    raise MeetingError("This transfer already has a result. Recover its original Mac cache before importing again.")
                                folder = ingest(store, source, identity, data, date)
                                link = local(folder, ".phone.json")
                                summary["imported"] += 1
                            latest = get(store)
                            if latest["exchange"] != destination:
                                raise MeetingError("The sync folder changed. Reconnect before continuing.")
                            output = response(store, folder, link, latest)
                            if get(store) != latest:
                                raise MeetingError("Settings changed. Sync again.")
                            emit(results, output)
                            summary["synced"] += 1
                    except FileNotFoundError:
                        summary["waiting"] += 1
                    except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError, RecursionError, MeetingError) as error:
                        if len(summary["errors"]) < 8:
                            summary["errors"].append(str(error) if isinstance(error, MeetingError)
                                                     else "Check the private folder for a damaged or unsafe transfer.")
    return summary
