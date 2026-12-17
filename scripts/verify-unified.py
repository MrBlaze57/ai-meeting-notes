"""Smoke test the actual embedded runtime in a temporary library, without launching its UI or audio."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / ".build/launcher/AI Meeting Notes.app"
RUNTIME = APP / "Contents/Resources/MeetingRuntime"
SOURCES = ROOT / "plugins/ai-meeting-notes"
HELPER = APP / "Contents/Helpers/MeetingRecorder.app"
SERVER = RUNTIME / "server"


def check_bundle():
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(APP)], check=True)
    launcher = plistlib.loads((APP / "Contents/Info.plist").read_bytes())
    capture = plistlib.loads((HELPER / "Contents/Info.plist").read_bytes())
    assert launcher["LSMultipleInstancesProhibited"] and capture["LSUIElement"]
    assert launcher["CFBundleShortVersionString"] == capture["CFBundleShortVersionString"]
    assert launcher["NSCalendarsFullAccessUsageDescription"] and launcher["NSRemindersFullAccessUsageDescription"]
    assert (HELPER / "Contents/MacOS/MeetingRecorder").read_bytes() == (SOURCES / "bin" / HELPER.name / "Contents/MacOS/MeetingRecorder").read_bytes()
    assert set(p.name for p in SERVER.iterdir()) == set(p.name for p in (SOURCES / "server").glob("*.py"))
    for path in RUNTIME.rglob("*"):
        if path.is_file():
            assert path.read_bytes() == (SOURCES / path.relative_to(RUNTIME)).read_bytes(), path
    assert "meetings_page_id" not in json.loads((RUNTIME / "config.json").read_text())


def run(name, data, args=()):
    command = ["/usr/bin/python3", "-B", str(SERVER / name), *map(str, args)]
    output = subprocess.run(command, input=data, capture_output=True, text=True, check=True, timeout=25)
    return [json.loads(line) for line in output.stdout.splitlines()]


def check_speech(tmp):
    """Use synthesized speech, a cached model and the actual embedded worker. No live input or upload."""
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(SERVER))
    from core import Store, digest, read_json, transcription_options
    import preferences
    import speakers
    from worker import work

    options = transcription_options("base")
    if not options:
        raise RuntimeError("Install and cache a base model before running the speech fixture.")
    engine = options[0]
    if engine["engine"] == "mlx":
        if not Path(engine["model"]).is_absolute():
            raise RuntimeError("The MLX base model is not cached.")
    elif not (Path.home() / ".cache/whisper/base.pt").is_file():
        raise RuntimeError("The Whisper base model is not cached.")
    os.environ["MEETING_NOTES_TRANSCRIPTION_ENGINE"] = engine["engine"]
    os.environ["HF_HUB_OFFLINE"] = "1"
    store = Store(tmp / "speech-cache")
    preferences.save(store, dict(vocabulary=["launch", "project"]))
    sample = tmp / "voice.aiff"
    phrase = ("Today we reviewed the project plan. The launch will be on Friday. "
              "We still need to review the budget. The final decision is to meet again on Monday.")
    subprocess.run(["/usr/bin/say", "-o", str(sample), phrase], check=True, timeout=30)
    raw = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                   "-of", "csv=p=0", str(sample)]).strip()
    duration = float(raw) if raw and raw != b"N/A" else 0
    if duration < 4:
        raise RuntimeError("macOS speech synthesis was unavailable.")
    mid = store.import_file(str(sample))["meeting"]["id"]
    folder = store.folder(mid)
    work(store, mid, "transcribe", "base", "en")
    job = store.job(folder, "transcribe")
    transcript = store.read_transcript(mid)
    segments = transcript["segments"]
    assert not transcript["next_segment"] and "monday" in segments[-1]["text"].casefold(), segments
    speakers.analyze(store, {"meeting": mid})
    groups = speakers.public_rows(store, folder, transcript)
    assert groups and not (store.home / ".speaker-memory.json").exists()
    # Supply fixture notes rather than invoking Codex or Pages.
    store.save_notes(mid, transcript["revision"], dict(summary=[dict(text="Meet again on Monday.",
                     evidence=[segments[-1]["id"]])], topics=[], actions=[], decisions=[], open_questions=[], uncertainties=[]))
    work(store, mid, "prepare")
    assets = read_json(folder / "publication-manifest.json")["assets"]
    assert sorted(a["kind"] for a in assets) == ["recording", "transcript"]
    for item in assets:
        file = Path(item["path"])
        assert file.stat().st_size == item["byte_size"] > 0 and digest(file) == item["sha256"]
        if item["kind"] == "transcript":
            assert "monday" in file.read_text().casefold()
        else:
            copied = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                                   "-of", "csv=p=0", str(file)]))
            assert abs(duration - copied) < 0.5
    assert not (folder / "finish-job.json").exists()
    print(f"Verified {duration:.1f}s of synthesized speech via {job['engine']} in {job['transcription_seconds']:.2f}s, "
          "including the final segment, local voice analysis, MP3 duration and attachment digests.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--speech", action="store_true", help="Also exercise a cached local model and audio preparation")
    args = parser.parse_args()
    check_bundle()
    with tempfile.TemporaryDirectory(prefix="app-verify-") as tmp:
        cache = Path(tmp) / "cache"
        source = Path(tmp) / "demo.txt"
        source.write_text("First segment.\n\nFinal segment.")
        prefs, = run("control.py", '{"operation":"inspect"}', [cache])
        assert prefs["volume"] == "off" and not prefs["preferences"]["phoneProcess"]
        listing, = run("assistant.py", json.dumps(dict(operation="import", path=str(source))), [cache])
        meeting, = listing["meetings"]
        assert meeting["retry"] and not meeting["verified"]
        calls = [{"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
                 {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "meeting_status", "arguments": {}}},
                 {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "read_transcript",
                  "arguments": {"meeting_id": meeting["meeting"]}}}]
        tools, setup, transcript = run("main.py", "\n".join(map(json.dumps, calls)) + "\n", ["--stdio", "--home", cache])
        assert len(tools["result"]["tools"]) == 13
        state = json.loads(setup["result"]["content"][0]["text"])
        assert not state["active_recordings"] and state["recorder_built"] and state["meeting_detection"]["state"] == "not_started"
        content = json.loads(transcript["result"]["content"][0]["text"])
        assert content["segments"][-1]["text"] == "Final segment."
        assert not list(cache.glob("*/finish-job.json"))
        if args.speech:
            check_speech(Path(tmp))
    check_bundle()
    print("Verified bundle signatures, embedded source parity, app identities, Settings, local import and MCP readback.")
