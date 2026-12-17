"""Synthetic Swift → local Mac exchange → Swift. No capture, worker or live page."""
import subprocess
import sys
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "plugins/ai-meeting-notes/server"))
from core import Store, read_json, write_json
from insights import folders
from phone_bridge import sync
from preferences import save


def phone(phase):
    subprocess.run([str(binary), str(root), phase], check=True)


def exchange(imported):
    with patch.object(store, "finish_meeting", side_effect=AssertionError("No processing in fixture")):
        status = sync(store)
    assert status["imported"] == imported and status["synced"] == 1, status
    assert status["waiting"] == 0 and not status["errors"], status


if __name__ == "__main__":
    root = Path(sys.argv[1]).resolve()
    binary = Path(sys.argv[2]).resolve()
    root.mkdir(parents=True, exist_ok=False)
    phone("send")
    store = Store(root / "mac")
    store.configure_destination("page_Synthetic")
    save(store, {"exchange": str(root / "exchange"), "phoneReturns": True,
                 "phoneHistory": True, "phoneProcess": False})
    exchange(1)
    exchange(0)
    phone("imported")
    folder, = folders(store)
    meta = read_json(folder / "meeting.json")
    assert meta["title"] == "Weekly plan — Café" and meta["review"] is True
    assert (folder / "source.caf").read_bytes() == b"sample"
    assert not (folder / ".library-workspace.json").exists()
    transcript = store.put_transcript(folder, [dict(text="Approved the budget.", start=0)], "fixture")
    store.save_notes(folder.name, transcript["revision"], dict(
        summary=[dict(text="Budget approved", evidence=[0])], decisions=[], topics=[],
        open_questions=[], uncertainties=[], actions=[]))
    exchange(0)
    phone("review")
    notes = read_json(folder / "notes.json")
    revisions = dict(notes_revision=notes["revision"], transcript_revision=transcript["revision"])
    # Local mock receipts exercise the serialization path. No live approval or publication.
    write_json(folder / "approval.json", dict(destination="page_Synthetic", **revisions))
    write_json(folder / "publication.json", dict(state="complete", parent_id="page_Synthetic",
        page_id="page_Fixture", page_url="https://chatgpt.com/space/page_Fixture", **revisions))
    exchange(0)
    phone("published")
    previous = read_json(folder / "publication.json")
    write_json(folder / "publication.json", dict(previous, check_error="Synthetic recheck failed"))
    exchange(0)
    phone("error")
    print("Synthetic Swift ↔ Python import, idempotent retry, review hold, optional fields and history passed.")
