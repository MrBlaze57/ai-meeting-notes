"""Consent-driven, local speaker estimates. Never send voice templates to the notes model."""
from __future__ import annotations

import json
import math
import subprocess
import uuid

from core import ACTIVE, MeetingError, recorder_app, text, write_json
from insights import local


def distance(x, y):
    pitch = abs(math.log2(x["pitch"] / y["pitch"]))
    spectrum = math.sqrt(sum((a-b)**2 for a, b in zip(x["envelope"], y["envelope"])) / 12)
    return math.hypot(1.3 * pitch, spectrum)


def centroid(rows):
    total = sum(row["support"] for row in rows)
    return dict(pitch=sum(row["pitch"] * row["support"] for row in rows) / total,
                envelope=[sum(row["envelope"][i] * row["support"] for row in rows) / total for i in range(12)],
                support=total)


def cluster(rows):
    # Start from longer voiced excerpts. Avoid claiming a speaker for quiet or ambiguous passages.
    groups = []
    for row in sorted(rows, key=lambda r: -r["support"]):
        closest = min(groups, key=lambda g: distance(g["center"], row), default=None)
        if closest is None or distance(closest["center"], row) > 0.68:
            if len(groups) < 16:
                groups.append(dict(center=row, segments=[row["segment"]]))
        else:
            closest["segments"].append(row["segment"])
            closest["center"] = centroid([closest["center"], row])
    groups.sort(key=lambda g: min(g["segments"]))
    return groups


def features(store, folder, revision):
    if store.recorder(folder)["state"] in ACTIVE:
        raise MeetingError("Stop the recording before estimating speakers.")
    if not (folder / "audio.wav").is_file():
        raise MeetingError("Process the local recording first. Speaker estimates require timestamped audio.")
    try:
        result = subprocess.run([str(recorder_app() / "Contents/MacOS/MeetingRecorder"), "--speaker-analysis",
                                 str(folder)], stdin=subprocess.DEVNULL, capture_output=True, timeout=300, check=True)
        parsed = json.loads(result.stdout)
    except (subprocess.SubprocessError, ValueError, OSError) as exc:
        raise MeetingError("Couldn’t analyze this recording. Check the audio and installed recorder.") from exc
    if parsed.get("revision") != revision:
        raise MeetingError("The transcript changed. Refresh before estimating speakers.")
    rows = parsed["rows"]
    if not rows:
        raise MeetingError("No clear, sustained speech was detected. Use individual transcript labels instead.")
    return rows


def analyze(store, args):
    folder = store.folder(args["meeting"])
    transcript = local(folder, "transcript.json")
    if not transcript.get("revision"):
        raise MeetingError("Wait for the transcript to finish.")
    revision = transcript["revision"]
    groups = cluster(features(store, folder, revision))
    with store.lock():
        if revision != local(folder, "transcript.json").get("revision"):
            raise MeetingError("The transcript changed. Refresh before estimating speakers.")
        prior = local(folder, ".speaker-groups.json")
        existing = prior.get("groups", []) if prior.get("revision") == revision else []
        profiles = local(store.home, ".speaker-memory.json")
        saved = []
        for index, group in enumerate(groups):
            ids = sorted(group["segments"])
            if not all(type(i) is int and 0 <= i < len(transcript["segments"]) for i in ids):
                raise MeetingError("Invalid speaker positions. Refresh before estimating speakers.")
            previous = next((g for g in existing if g["segments"] == ids), {})
            matches = sorted((distance(group["center"], profile["center"]), key) for key, profile in profiles.items())
            suggestion = None
            if matches and matches[0][0] < 0.28 and (len(matches) == 1 or matches[1][0] - matches[0][0] > 0.12):
                suggestion = matches[0][1]
            saved.append(dict(id=previous.get("id", uuid.uuid4().hex), name=previous.get("name", ""),
                              segments=ids, seconds=transcript["segments"][ids[0]]["start"],
                              profile=previous.get("profile"), suggestion=suggestion))
        # Features are discarded after clustering unless the user explicitly chooses Remember.
        persist(folder, revision, saved)


def persist(folder, revision, groups):
    write_json(folder / ".speaker-groups.json", dict(revision=revision, groups=groups))
    write_json(folder / ".speaker-labels.json", dict(revision=revision, labels={
        str(i): g["name"] for g in groups if g["name"] for i in g["segments"]}))


def public_rows(store, folder, transcript):
    state = local(folder, ".speaker-groups.json")
    if not state or state.get("revision") != transcript.get("revision"):
        return []
    profiles = local(store.home, ".speaker-memory.json")
    return [dict(id=g["id"], name=g["name"] or f"Speaker {i+1}", seconds=g["seconds"], segments=g["segments"],
                 remembered=g.get("profile") in profiles or (not g["name"] and g.get("suggestion") in profiles),
                 confirmed=bool(g["name"]),
                 suggestion=None if g["name"] else profiles.get(g.get("suggestion"), {}).get("name"))
            for i, g in enumerate(state["groups"])]


def label(store, args):
    folder = store.folder(args["meeting"])
    name = text(args["name"], "Name", 120) if args["name"] != "" else ""
    remember = args.get("remember", False)
    forget = args.get("forget", False)
    if type(remember) is not bool or type(forget) is not bool or (remember and (forget or not name)):
        raise MeetingError("Confirm a name before remembering a voice.")
    revision = args["revision"]
    rows = features(store, folder, revision) if remember else []
    with store.lock():
        state = local(folder, ".speaker-groups.json")
        if revision != state.get("revision") or revision != local(folder, "transcript.json").get("revision"):
            raise MeetingError("The transcript changed. Estimate speakers again.")
        group = next((g for g in state["groups"] if g["id"] == args["id"]), None)
        if not group:
            raise MeetingError("This estimate is no longer available.")
        profiles = local(store.home, ".speaker-memory.json")
        if forget:
            for key in ("profile", "suggestion"):
                profiles.pop(group.get(key), None)
                group[key] = None
        else:
            if group.get("name") != name and group.get("profile"):
                profiles.pop(group["profile"], None)
                group["profile"] = None
            group["name"] = name
            if remember:
                ids = set(group["segments"])
                sample = [row for row in rows if row["segment"] in ids]
                if not sample or sum(r["support"] for r in sample) < 8:
                    raise MeetingError("Not enough clear speech to remember this speaker. Save a meeting-only label.")
                key = group.get("profile") or uuid.uuid4().hex
                profiles[key] = dict(name=name, center=centroid(sample))
                group["profile"] = key
        write_json(store.home / ".speaker-memory.json", profiles)
        persist(folder, revision, state["groups"])
