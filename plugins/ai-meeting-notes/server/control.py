"""Private foreground-app API. Never accessible as an MCP tool or a background notes capability."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
from core import MeetingError, Store, transcription_options, write_json
import preferences
from storage import Vault, prune


def inspect(store, vault):
    engines = transcription_options()
    missing = [name for name in ("ffmpeg", "ffprobe", "codex") if not shutil.which(name)]
    if not engines:
        missing.append("Whisper or MLX Whisper")
    return dict(preferences=preferences.get(store), destination=store.configuration().get("meetings_page_url"),
                engine=engines[0]["engine"] if engines else None, missing=missing, volume=vault.status(),
                available=shutil.disk_usage(store.home).free, voiceMemory=(store.home / ".speaker-memory.json").exists())


def handle(home, data):
    operation = data["operation"]
    vault = Vault(home)
    if operation == "openVault":
        vault.unlock(data["password"])
    if vault.status() == "locked":
        if operation == "inspect":
            return dict(volume="locked")
        raise MeetingError("Unlock the encrypted cache before continuing.")
    store = Store(home)
    if operation == "closeVault":
        vault.lock()
        return dict(volume="locked")
    if operation == "createVault":
        backup = vault.create(data["password"])
        return {**inspect(Store(home), vault), "backup": backup}
    if operation == "save":
        preferences.save(store, data["preferences"])
    elif operation == "destination":
        match = re.fullmatch(r"(?:https://chatgpt\.com/space/)?(page_[a-zA-Z0-9]+)/?", data["page"].strip())
        if not match:
            raise MeetingError("Paste the canonical Meetings page link or its page ID.")
        from space_reader import run
        page = match[1]
        evidence, _ = run("Read this exact Meetings parent using read_page: " + page +
                          ". Do not follow links or access other pages. Return whether this page is writable.")
        meta = evidence.pages.get(page, ({}, ""))[0]
        if not meta.get("access", {}).get("can_write"):
            raise MeetingError("Couldn’t confirm write access to this Meetings page.")
        store.configure_destination(page)
    elif operation == "forget":
        with store.lock():
            (store.home / ".speaker-memory.json").unlink(missing_ok=True)
    elif operation in ("startup", "maintain", "sync"):
        from phone_bridge import sync
        if operation == "startup":
            store.resume_pending()
        phone = sync(store)
        report = prune(store) if operation == "maintain" else {}
        return {"phone": phone, "pruned": report}
    elif operation in ("checkUpdate", "installUpdate", "rollback"):
        from updates import request
        return request(store, operation, data)
    elif operation not in ("inspect", "openVault"):
        raise MeetingError("Unknown recorder control.")
    return inspect(store, vault)


if __name__ == "__main__":
    try:
        if os.environ.get("MEETING_NOTES_AUTOMATION_ID"):
            raise MeetingError("Settings are only available in the app.")
        result = handle(Path(sys.argv[1]), json.load(sys.stdin))
        print(json.dumps(result, allow_nan=False))
    except (ValueError, TypeError, KeyError, OSError, MeetingError, subprocess.SubprocessError) as error:
        print(json.dumps({"error": str(error)}))
