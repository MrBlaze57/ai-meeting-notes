"""Private, local preferences and revision-bound publication approval."""
from __future__ import annotations

import re
from pathlib import Path
from core import MeetingError, now, read_json, text, write_json

TEMPLATES = {
    "general": "Write a concise recap of the main outcomes and next steps.",
    "client": "Lead with client priorities and commitments. Group service issues, requested changes, "
              "commercial decisions and follow-ups. Separate promises from requests.",
    "operations": "Group by operating area. Call out exact metrics with their units and periods, "
                  "staffing, safety concerns, variances, blockers, decisions and accountable follow-ups.",
    "one_on_one": "Organize by wins, challenges, feedback, support requested, goals and agreed commitments. "
                  "Preserve important nuance without inferring performance ratings.",
    "brainstorm": "Group ideas by theme. Preserve alternatives, open hypotheses and experiments. "
                  "Treat an idea as a decision only if explicitly adopted.",
    "custom": "",
}
DEFAULTS = dict(template="general", review=False, customTemplate="", vocabulary=[],
                exchange="", phoneProcess=False, phoneReturns=False, phoneHistory=False, retentionDays=0)


def validate(values):
    if not isinstance(values, dict) or set(values) - set(DEFAULTS):
        raise MeetingError("Unknown preference. Reload Settings.")
    prefs = {**DEFAULTS, **values}
    for name in ("review", "phoneProcess", "phoneReturns", "phoneHistory"):
        if type(prefs[name]) is not bool:
            raise MeetingError("Invalid preference for " + name)
    if prefs["template"] not in TEMPLATES:
        raise MeetingError("Unknown note template.")
    custom = prefs["customTemplate"]
    if not isinstance(custom, str) or len(custom) > 2000 or "\0" in custom:
        raise MeetingError("Keep custom writing guidance within 2,000 characters.")
    if prefs["template"] == "custom" and not custom.strip():
        raise MeetingError("Enter writing guidance for your custom template.")
    words = prefs["vocabulary"]
    if not isinstance(words, list) or len(words) > 100:
        raise MeetingError("Enter up to 100 vocabulary terms.")
    terms = [text(word, "Vocabulary term", 80) for word in words]
    if any(re.search(r"[\x00-\x1f\x7f]", word) for word in terms) or len(", ".join(terms)) > 800:
        raise MeetingError("Use short, single-line vocabulary terms totaling up to 800 characters.")
    prefs["vocabulary"] = list(dict.fromkeys(terms))
    exchange = prefs["exchange"]
    if not isinstance(exchange, str) or "\0" in exchange or (exchange and not Path(exchange).is_absolute()):
        raise MeetingError("Select a private sync folder.")
    if not exchange and (prefs["phoneProcess"] or prefs["phoneReturns"] or prefs["phoneHistory"]):
        raise MeetingError("Connect a private phone folder before enabling sync.")
    if type(prefs["retentionDays"]) is not int or prefs["retentionDays"] not in (0, 7, 30, 90, 180, 365):
        raise MeetingError("Unknown local retention period.")
    return prefs


def get(store):
    return validate(read_json(store.home / "preferences.json", {}))


def save(store, changes):
    with store.lock():
        prior = get(store)
        prefs = validate({**prior, **changes})
        if prefs["exchange"] and prefs["exchange"] != prior["exchange"]:
            path = Path(prefs["exchange"])
            if not path.is_dir() or path.is_symlink() or path.resolve() == Path.home() or path.resolve() == Path("/") \
                    or path.resolve() in (store.home, *store.home.parents) or store.home in path.resolve().parents:
                raise MeetingError("Choose a dedicated private folder outside the meeting cache.")
            prefs["exchange"] = str(path.resolve())
        write_json(store.home / "preferences.json", prefs)
        return prefs


def capture_options(store, template=None, review=None):
    prefs = get(store)
    choice = template if template is not None else prefs["template"]
    if choice not in TEMPLATES or (choice == "custom" and not prefs["customTemplate"].strip()):
        raise MeetingError("Choose a configured note template.")
    if review is not None and type(review) is not bool:
        raise MeetingError("Review preference must be true or false.")
    return {"template": choice, "review": prefs["review"] if review is None else review}


def pending_review(store, folder):
    """Only an explicit approval for this exact draft and target can unlock publication."""
    if not read_json(folder / "meeting.json", {}).get("review"):
        return False
    approval = read_json(folder / "approval.json", {})
    notes = read_json(folder / "notes.json", {})
    target = store.configuration().get("meetings_page_id")
    return not (target and notes.get("revision") and approval.get("destination") == target
                and approval.get("notes_revision") == notes["revision"]
                and approval.get("transcript_revision") == notes.get("transcript_revision")
                and notes.get("transcript_revision") == read_json(folder / "transcript.json", {}).get("revision"))


def require_approval(store, folder):
    if pending_review(store, folder):
        raise MeetingError("Review these notes in Sync Center and approve the current draft before publishing.")


def decide(store, args, revise=False):
    folder = store.folder(args["meeting"])
    with store.lock():
        meta = read_json(folder / "meeting.json")
        notes = read_json(folder / "notes.json", {})
        status = store.status(folder.name)
        store.check_destination(status["publication"], allow_legacy=True)
        target = store.configuration().get("meetings_page_id")
        if not meta.get("review") or not status["notes_current"] or not notes.get("revision") \
                or notes["revision"] != args["notesRevision"] or status["workflow"]["state"] in ("running", "queued") \
                or not pending_review(store, folder):
            raise MeetingError("This draft changed or is no longer waiting for review. Refresh Sync Center.")
        if not revise and (not target or target != args.get("destination")):
            raise MeetingError("The Meetings page is missing or changed. Check the destination and review again.")
        if revise:
            write_json(folder / "revision-request.json", {
                "instructions": text(args["instructions"], "Revision instructions", 2000),
                "notes_revision": notes["revision"]})
        else:
            write_json(folder / "approval.json", {"notes_revision": notes["revision"],
                "transcript_revision": notes["transcript_revision"], "destination": target, "approved_at": now()})
            (folder / "revision-request.json").unlink(missing_ok=True)
    return store.finish_meeting(folder.name, retry=True)
