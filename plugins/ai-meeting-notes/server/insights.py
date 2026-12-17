"""Build claims and meeting briefs only from the current, evidence-backed local revisions."""
from __future__ import annotations

import datetime as dt
import hashlib
import json
import re

from core import MeetingError, read_json, text, write_json
from preferences import pending_review


def folders(store):
    for path in store.home.iterdir():
        if re.fullmatch("[0-9a-f]{32}", path.name) and not path.is_symlink() and (path / "meeting.json").is_file():
            yield path


def local(folder, name):
    path = folder / name
    if path.is_symlink():
        raise MeetingError("Unexpected meeting file link.")
    return read_json(path, {})


def current(notes, transcript):
    return bool(transcript.get("revision") and notes.get("transcript_revision") == transcript["revision"]
                and notes.get("revision"))


def task_rows(folder, base, notes, transcript):
    overrides = local(folder, ".action-status.json")
    for index, action in enumerate(notes["notes"]["actions"]):
        key = hashlib.sha256(json.dumps([notes["revision"], index, action], sort_keys=True).encode()).hexdigest()
        change = overrides.get(key, {})
        segment = transcript["segments"][action["evidence"][0]]
        yield dict(base, id=key, task=action["task"], owner=action["owner"], due=action["due_date"],
                   seconds=segment.get("start"), segment=segment["id"], done=change.get("done", False),
                   priority=change.get("priority", "Normal"))


def normalized(value):
    return " ".join(re.findall(r"\w+", value.casefold()))


def series_title(folder, title):
    label = local(folder, ".series.json").get("title")
    if label:
        return label
    # Avoid joining unrelated untitled recordings. Only strip clear date affixes.
    clean = re.sub(r"^\d{4}-\d\d-\d\d\s+[—–-]\s+|\s+[—–-]\s+\d{4}-\d\d-\d\d$", "", title).strip()
    if normalized(clean) in ("", "meeting", "new meeting", "online meeting", "in person meeting", "untitled"):
        return ""
    return clean


def group(store, args):
    with store.lock():
        folder = store.folder(args["meeting"])
        title = args["title"]
        if title == "":
            (folder / ".series.json").unlink(missing_ok=True)
        else:
            write_json(folder / ".series.json", {"title": text(title, "Series name", 200)})


def brief(store, args):
    if args.get("meeting"):
        selected = store.folder(args["meeting"])
        title = series_title(selected, local(selected, "meeting.json")["title"])
    else:
        title = text(args["title"], "Calendar title", 500)
    key = normalized(title)
    history = []
    for folder in folders(store):
        try:
            meta = local(folder, "meeting.json")
            if not key or meta["id"] != folder.name or normalized(series_title(folder, meta["title"])) != key:
                continue
            notes = local(folder, "notes.json")
            transcript = local(folder, "transcript.json")
            if not current(notes, transcript):
                continue
            base = dict(meeting=folder.name, title=meta["title"], date=meta["meeting_date"])
            claims = {}
            for field in ("decisions", "open_questions"):
                claims[field] = []
                for item in notes["notes"][field]:
                    i = item["evidence"][0]
                    claims[field].append(dict(base, quote=item["text"], segment=i,
                                              seconds=transcript["segments"][i].get("start")))
            history.append((base["date"], meta["created_at"], claims, list(task_rows(folder, base, notes, transcript)), folder.name))
        except (OSError, ValueError, TypeError, IndexError, KeyError, AttributeError, MeetingError):
            continue
    history.sort(key=lambda row: (row[0], row[1]), reverse=True)
    decisions, questions, tasks, repeats = {}, {}, {}, {}
    for _, _, claims, actions, _ in history:
        for field, dest in (("decisions", decisions), ("open_questions", questions)):
            for item in claims[field]:
                dest.setdefault(normalized(item["quote"]), item)
        seen = set()
        for task in actions:
            k = (normalized(task["owner"] or ""), normalized(task["task"]))
            tasks.setdefault(k, task)
            if k not in seen:
                repeats[k] = repeats.get(k, 0) + 1
                seen.add(k)
    today = dt.date.today().isoformat()
    pending = [(k, t) for k, t in tasks.items() if not t["done"]]
    pending.sort(key=lambda pair: (pair[1]["due"] or "9999", pair[1]["priority"] != "High", -repeats[pair[0]]))
    progress, agenda = [], []
    if history:
        progress.append(f"{len(tasks)-len(pending)} commitments marked done · {len(pending)} open")
    for task in tasks.values():
        if task["done"] and len(progress) < 6:
            progress.append("Completed · " + task["task"])
    for k, task in pending:
        due = task["due"]
        timing = (" · " + ("overdue since " if due < today else "due ") + due) if due else ""
        again = f" · raised in {repeats[k]} meetings" if repeats[k] > 1 else ""
        agenda.append(f"{task['owner'] or 'Confirm owner'} — {task['task']}{timing}{again}")
    # Do not infer closure merely because a question no longer appears in the latest notes.
    agenda.extend("Check whether resolved — " + item["quote"] for item in list(questions.values())[:4])
    if not agenda and decisions:
        agenda.append("Review the impact of the latest decision — " + next(iter(decisions.values()))["quote"])
    return dict(title=title, meetings=len(history), actions=[t for _, t in pending], ids=[r[4] for r in history],
                decisions=list(decisions.values())[:12],
                questions=list(questions.values())[:12], agenda=agenda, progress=progress)


def draft(meta, notes):
    lines = ["Subject: Follow-up — " + " ".join(meta["title"].splitlines()), "", "Hi everyone,", "",
             f"Thanks for meeting on {meta['meeting_date']}. Here’s what I took away.", ""]
    lines.extend(item["text"] for item in notes["summary"][:3])
    for key, heading in (("decisions", "What we agreed"), ("actions", "Next steps"),
                         ("open_questions", "Still open")):
        if not notes[key]:
            continue
        lines += ["", heading]
        for item in notes[key]:
            if key == "actions":
                lead = item["owner"] or "Owner to confirm"
                due = " · due " + item["due_date"] if item["due_date"] else ""
                lines.append(f"• {lead} — {item['task']}{due}")
            else:
                lines.append("• " + item["text"])
    lines += ["", "Please flag anything I missed or misunderstood.", "", "Thanks!"]
    return "\n".join(lines)


def details(store, args):
    from speakers import public_rows
    folder = store.folder(args["meeting"])
    meta, transcript, entry = (local(folder, name + ".json") for name in ("meeting", "transcript", "notes"))
    result = dict(series=brief(store, args), revision=transcript.get("revision", ""),
                  canAnalyze=(folder / "audio.wav").is_file() and bool(transcript.get("segments")),
                  chapters=[], points=[], speakers=public_rows(store, folder, transcript), draft="", review=False)
    if not current(entry, transcript):
        return result
    notes = entry["notes"]
    result.update(notesRevision=entry["revision"], draft=draft(meta, notes), review=pending_review(store, folder))
    if result["review"]:
        result["reviewMarkdown"] = store.render_notes(folder)
        result["destination"] = store.configuration().get("meetings_page_id")
    segments = transcript["segments"]
    for topic in notes["topics"]:
        evidence = [index for p in topic["points"] for index in p["evidence"]]
        if evidence:
            first = min(evidence)
            result["chapters"].append(dict(title=topic["topic"], segment=first, seconds=segments[first].get("start")))
    result["chapters"].sort(key=lambda row: row["segment"])
    for key, kind in (("summary", "Summary"), ("decisions", "Decision"), ("actions", "Action"),
                      ("open_questions", "Open question"), ("uncertainties", "Uncertain")):
        for item in notes[key]:
            first = item["evidence"][0]
            result["points"].append(dict(kind=kind, text=item.get("text") or item.get("task"),
                                         seconds=segments[first].get("start"), segment=first))
    # Never pair a concurrently changed preview with an earlier approval token.
    if entry.get("revision") != local(folder, "notes.json").get("revision") or \
            transcript.get("revision") != local(folder, "transcript.json").get("revision"):
        raise MeetingError("This meeting changed. Reload its notes.")
    return result
