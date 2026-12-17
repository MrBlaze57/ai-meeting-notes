"""End-to-end local checks. No real microphone, accounts, messages, Pages or remote calls."""
import datetime as dt
import hashlib
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import uuid
import wave

PLUGIN = Path(__file__).resolve().parents[1] / "plugins/ai-meeting-notes"
sys.path.insert(0, str(PLUGIN / "server"))
import assistant
import control
import insights
import phone_bridge
import preferences
import space_reader
import speakers
import storage
import worker
import workflow
from core import MeetingError, Store, read_json, write_json, recorder_app
from main import dispatch


class Fixture(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.store = Store(self.root / "cache")
        self.store.configure_destination("page_Test")
        self.folder, self.meta = self.store.create("Review", "import", meeting_date="2026-12-10")
        self.mid = self.folder.name
        self.transcript = self.store.put_transcript(self.folder, [
            dict(text="Review the budget", start=0, end=1),
            dict(text="Increase staffing", start=1, end=2),
            dict(text="I will send it", start=2, end=3)], "fixture")
        self.notes = dict(summary=[dict(text="Reviewed budget.", evidence=[0])],
                          topics=[dict(topic="Staffing", points=[dict(text="Increase staffing", evidence=[1])]),
                                  dict(topic="Budget", points=[dict(text="Budget", evidence=[0])])],
                          decisions=[dict(text="Increase staffing.", evidence=[1])],
                          actions=[dict(task="Send it", owner="Lee", due_date="2026-12-11", evidence=[2])],
                          open_questions=[dict(text="How much?", evidence=[0])], uncertainties=[])

    def save(self):
        return self.store.save_notes(self.mid, self.transcript["revision"], self.notes)["notes_revision"]

    def review(self):
        write_json(self.folder / "meeting.json", dict(self.meta, review=True))
        return self.save()

    def fake_turn(self):
        write_json(self.folder / "finish-job.json", dict(state="queued", attempt="token"))

    def publish(self):
        revision = self.save()
        asset = dict(name="recording-part-001.mp3", sha256="a"*64, kind="recording", byte_size=120)
        manuscript = dict(name="full-transcript.md", sha256="b"*64, kind="transcript", byte_size=100)
        self.assets = [asset, manuscript]
        manifest = dict(transcript_revision=self.transcript["revision"], notes_revision=revision, assets=self.assets)
        write_json(self.folder / "publication-manifest.json", manifest)
        self.store.receipt(self.mid, "page", "page_Fixture", "https://chatgpt.com/space/page_Fixture")
        for i, entry in enumerate(self.assets):
            self.store.receipt(self.mid, "asset", "page_Fixture", asset_name=entry["name"],
                reference=f"library-file:file{i}", sha256=entry["sha256"], verified=True, byte_size=entry["byte_size"])
        self.store.receipt(self.mid, "complete", "page_Fixture", verified=True)
        write_json(self.folder / "finish-job.json", dict(state="complete"))

    def evidence(self):
        result = space_reader.Readback()
        def observe(tool, data):
            result.observe(dict(item=dict(server="codex_apps", type="mcp_tool_call", tool="chatgpt_space." + tool,
                                         status="completed", result={"structured_content": data})))
        observe("read_page", dict(metadata=dict(page_id="page_Test"), content=dict(blocks=[
            dict(markdown="[Review](https://chatgpt.com/space/page_Fixture)")])))
        observe("read_page", dict(metadata=dict(page_id="page_Fixture", parent=dict(page_id="page_Test"),
            title="2026-12-10 — Review"), content=dict(blocks=[dict(markdown=self.mid + "\n## Summary\nIncrease staffing.\n"
                    "Transcript\n[Audio](library-file:file0)\n[Notes](library-file:file1)")])))
        observe("read_page_reference", dict(page_id="page_Fixture", reference="library-file:file1",
                                           byte_size=100, sha256="b"*64))
        observe("inspect_page_reference", dict(page_id="page_Fixture", reference="library-file:file0",
                                              byte_size=120, metadata_available=True))
        return result


class WorkflowTests(Fixture):
    def test_preferences_are_private_and_bound_at_start(self):
        prefs = preferences.save(self.store, dict(template="operations", review=True, vocabulary=["Towne", "Towne"]))
        self.assertEqual(prefs["vocabulary"], ["Towne"])
        self.assertNotIn("vocabulary", self.store.status()["destination"])
        folder, data = self.store.create("Weekly review", "in_person")
        self.assertTrue(data["review"])
        self.assertEqual(data["template"], "operations")
        self.assertFalse(self.store.create("Other", "online", review=False)[1]["review"])
        with self.assertRaises(MeetingError):
            dispatch(self.store, "start_recording", {"review": False})
        for invalid in ({"review": 1}, {"template": "custom"}, {"vocabulary": ["a\nb"]}, {"retentionDays": -1}):
            with self.assertRaises(MeetingError):
                preferences.save(self.store, invalid)
        cmd = workflow.command(self.store, folder)
        self.assertIn("staffing", cmd[-1])
        self.assertNotIn("connector_openai_pages", str(cmd))
        self.assertNotIn("record_publication", str(cmd))
        self.assertIn("MEETING_NOTES_DRAFT_ONLY", str(cmd))
        self.assertNotIn("Towne", str(cmd))

    def test_review_blocks_publish_and_retry_even_after_notes_are_saved(self):
        self.review()
        with self.assertRaises(MeetingError):
            self.store.publication(self.mid)
        with self.assertRaises(MeetingError):
            self.store.receipt(self.mid, "page", "page_Unexpected")
        self.fake_turn()
        with patch("workflow.publish") as call:
            workflow.finish(self.store, self.mid, "token")
        call.assert_not_called()
        self.assertEqual(self.store.job(self.folder, "finish")["state"], "review")
        state = assistant.snapshot(self.store)["meetings"][0]
        self.assertTrue(state["review"])
        self.assertFalse(state["retry"])
        draft = assistant.handle(self.store, dict(operation="insights", meeting=self.mid))
        self.assertTrue(draft["review"])
        self.assertIn("Increase staffing", draft["reviewMarkdown"])
        self.assertEqual(draft["destination"], "page_Test")

    def test_review_approval_scoped_to_target_and_exact_revision(self):
        revision = self.review()
        request = dict(operation="approve", meeting=self.mid, notesRevision=revision, destination="page_Wrong")
        with self.assertRaises(MeetingError):
            assistant.handle(self.store, request)
        request["destination"] = "page_Test"
        with patch.object(self.store, "finish_meeting") as launch:
            assistant.handle(self.store, request)
        launch.assert_called_once_with(self.mid, retry=True)
        self.assertFalse(preferences.pending_review(self.store, self.folder))
        self.store.configure_destination("page_Other")
        self.assertTrue(preferences.pending_review(self.store, self.folder))
        self.store.configure_destination("page_Test")
        self.save()
        self.assertTrue(preferences.pending_review(self.store, self.folder))
        with self.assertRaises(MeetingError):
            assistant.handle(self.store, request)

    def test_revision_requests_do_not_grant_publication(self):
        revision = self.review()
        with patch.object(self.store, "finish_meeting"):
            assistant.handle(self.store, dict(operation="revise", meeting=self.mid, notesRevision=revision,
                                             instructions="Emphasize the decision."))
        def draft(store, folder, progress):
            cmd = workflow.command(store, folder)
            self.assertIn("Emphasize", cmd[-1])
            self.assertNotIn("apps.connector_openai_pages", str(cmd))
            self.save()
        self.fake_turn()
        with patch("workflow.publish", side_effect=draft):
            workflow.finish(self.store, self.mid, "token")
        self.assertTrue(preferences.pending_review(self.store, self.folder))
        self.assertEqual(self.store.job(self.folder, "finish")["state"], "review")
        self.assertEqual(len(list((self.folder / "revisions").glob("*.json"))), 1)

    def test_chapters_recurring_commitments_and_source_links(self):
        self.save()
        other, data = self.store.create("2026-12-17 — Review", "import", meeting_date="2026-12-17")
        tr = self.store.put_transcript(other, self.transcript["segments"], "sample")
        self.store.save_notes(data["id"], tr["revision"], self.notes)
        value = insights.details(self.store, {"meeting": self.mid})
        self.assertEqual([c["title"] for c in value["chapters"]], ["Budget", "Staffing"])
        self.assertEqual(value["chapters"][1]["seconds"], 1)
        self.assertIn("Lee — Send it", value["draft"])
        self.assertIn("raised in 2 meetings", value["series"]["agenda"][0])
        self.assertEqual(value["series"]["actions"][0]["segment"], 2)
        self.assertEqual(value["series"]["decisions"][0]["meeting"], data["id"])
        assistant.update_task(self.store, dict(value["series"]["actions"][0], done=True))
        self.assertEqual(insights.brief(self.store, dict(title="Review"))["actions"], [])
        insights.group(self.store, dict(meeting=self.mid, title="Other series"))
        self.assertEqual(insights.brief(self.store, dict(title="Review"))["meetings"], 1)

    def test_readback_matches_current_link_and_file_evidence(self):
        self.publish()
        events = self.evidence()
        with patch("space_reader.run", return_value=(events, {})):
            self.assertTrue(space_reader.verify(self.store, self.mid))
            original = read_json(self.folder / "publication.json")["assets"]
            events.files[("page_Fixture", "library-file:file1", "read_page_reference")]["sha256"] = "wrong"
            self.assertFalse(space_reader.verify(self.store, self.mid))
            state = assistant.snapshot(self.store)["meetings"][0]
            self.assertFalse(state["verified"])
            self.assertTrue(state["checkError"])
            self.assertFalse(state["retry"])
            self.assertEqual(read_json(self.folder / "publication.json")["assets"], original)
            with self.assertRaises(MeetingError):
                self.store.finish_meeting(self.mid, retry=True)

    def test_readback_rejects_unavailable_audio_and_invented_page_results(self):
        self.publish()
        for reason in ("missing", "wrong-size", "wrong-parent", "no-index", "missing-notes"):
            evidence = self.evidence()
            if reason == "missing":
                evidence.files.clear()
            if reason == "wrong-size":
                evidence.files[("page_Fixture", "library-file:file0", "inspect_page_reference")]["byte_size"] = 127
            if reason == "wrong-parent":
                evidence.pages["page_Fixture"][0]["parent"] = {"page_id": "page_No"}
            if reason == "no-index":
                evidence.pages.pop("page_Test")
            if reason == "missing-notes":
                evidence.pages["page_Fixture"] = (evidence.pages["page_Fixture"][0], "Transcript")
            with self.subTest(reason=reason), patch("space_reader.run", return_value=(evidence, dict(success=True))):
                self.assertFalse(space_reader.verify(self.store, self.mid))

    def test_spaces_answers_only_cite_observed_meetings_and_verbatim_source(self):
        result = dict(answer="Staffing increased.", sources=[dict(page="page_Fixture", quote="Increase staffing.")])
        with patch("space_reader.run", return_value=(self.evidence(), result)):
            answer = assistant.handle(self.store, dict(operation="ask", scope="spaces", question="Staff changes?"))
            self.assertEqual(answer["citations"][0]["url"], "https://chatgpt.com/space/page_Fixture")
            result["sources"][0]["quote"] = "We agreed to launch."
            with self.assertRaises(MeetingError):
                assistant.handle(self.store, dict(operation="ask", scope="spaces", question="Staff changes?"))
        result["sources"][0] = dict(page="page_Test", quote="Review")
        with self.assertRaises(MeetingError):
            self.evidence().answer("page_Test", result)

    def test_native_segment_recovery_requires_conscious_publication(self):
        folder, _ = self.store.create("Interrupted", "in_person")
        write_json(folder / "recorder.json", {"state": "recording", "pid": 99999999, "tracks": {}})
        (folder / "microphone.segments").mkdir()
        def recover(cmd, **keywords):
            self.assertIn("--recover-segments", cmd)
            (folder / "microphone.caf").write_bytes(b"recovered")
            return Mock(stdout=json.dumps({"tracks": {"microphone": dict(file="microphone.caf", frames=2)}}))
        with patch("core.subprocess.run", side_effect=recover), patch("core.subprocess.Popen") as worker_proc:
            self.store.resume_pending()
            self.store.resume_pending()
            worker_proc.assert_not_called()
        self.assertTrue(self.store.has_saved_capture(folder, self.store.recorder(folder)))
        self.assertEqual(read_json(folder / "interrupted-recorder.json")["state"], "recording")

    @unittest.skipUnless((recorder_app() / "Contents/MacOS/MeetingRecorder").is_file(), "Build the native audio helper first")
    def test_acoustic_grouping_opt_in_profiles_and_forget(self):
        with wave.open(str(self.folder / "audio.wav"), "wb") as audio:
            audio.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
            for hz in [120, 235, 120]:
                audio.writeframes(b"".join(struct.pack("<h", int(10000*math.sin(2*math.pi*hz*i/16000)))
                                          for i in range(16000)))
        groups = assistant.handle(self.store, dict(operation="speakers", meeting=self.mid))["speakers"]
        self.assertEqual([g["segments"] for g in groups], [[0, 2], [1]])
        self.assertFalse((self.store.home / ".speaker-memory.json").exists())
        request = dict(operation="label", meeting=self.mid, revision=self.transcript["revision"],
                       id=groups[0]["id"], name="Morgan", remember=True)
        response = assistant.handle(self.store, request)
        self.assertEqual(response["speakers"][0]["name"], "Morgan")
        self.assertTrue(response["speakers"][0]["remembered"])
        self.assertNotIn("Morgan", (self.folder / "transcript.json").read_text())
        other, _ = self.store.create("Follow up", "import")
        (other / "audio.wav").write_bytes((self.folder / "audio.wav").read_bytes())
        write_json(other / "transcript.json", self.transcript)
        self.assertEqual(assistant.handle(self.store, dict(operation="speakers", meeting=other.name))
                         ["speakers"][0]["suggestion"], "Morgan")
        assistant.handle(self.store, dict(request, remember=False, forget=True))
        self.assertEqual(read_json(self.store.home / ".speaker-memory.json"), {})
        self.assertEqual(read_json(self.folder / ".speaker-labels.json")["labels"]["2"], "Morgan")


class StorageTests(Fixture):
    def setUp(self):
        super().setUp()
        self.exchange = self.root / "exchange"
        self.key = str(uuid.uuid4())
        self.incoming = self.exchange / "incoming" / self.key
        self.incoming.mkdir(parents=True)
        self.audio = self.incoming / "audio.caf"
        self.audio.write_bytes(b"fixture")
        self.manifest = dict(id=self.key, version=1, title="From phone", date="2026-12-10T15:04:00Z",
                             audio=self.audio.name, bytes=self.audio.stat().st_size,
                             sha256=hashlib.sha256(self.audio.read_bytes()).hexdigest(), notes="Private idea", review=True)
        write_json(self.incoming / "request.json", self.manifest)
        self.target = self.exchange / "results" / (self.key + ".json")

    def connect(self, **flags):
        preferences.save(self.store, dict(exchange=str(self.exchange), **flags))

    def test_offline_sync_is_opt_in_and_idempotent(self):
        self.assertEqual(phone_bridge.sync(self.store)["imported"], 0)
        self.connect()
        with patch.object(self.store, "finish_meeting") as publish:
            self.assertEqual(phone_bridge.sync(self.store)["imported"], 1)
            self.assertEqual(phone_bridge.sync(self.store)["imported"], 0)
            self.assertEqual(read_json(self.target)["status"], "imported")
            self.assertNotIn("Private idea", self.target.read_text())
            self.connect(phoneProcess=True)
            phone_bridge.sync(self.store)
            publish.assert_not_called()
        imported = next(f for f in insights.folders(self.store) if f != self.folder)
        self.assertTrue(read_json(imported / "meeting.json")["review"])
        self.assertEqual(read_json(imported / ".library-workspace.json")["draft"], "Private idea")
        self.assertEqual((imported / "source.caf").read_bytes(), b"fixture")
        write_json(self.incoming / "request.json", dict(self.manifest, review=False))
        self.assertTrue(phone_bridge.sync(self.store)["errors"])

    def test_invalid_audio_hash_and_symlink_cannot_trigger_processing(self):
        self.connect(phoneProcess=True)
        with patch.object(self.store, "finish_meeting") as publish:
            self.audio.write_bytes(b"altered")
            self.assertTrue(phone_bridge.sync(self.store)["errors"])
            self.audio.unlink()
            self.audio.symlink_to(self.folder / "meeting.json")
            self.assertTrue(phone_bridge.sync(self.store)["errors"])
            publish.assert_not_called()
            self.assertEqual(list(insights.folders(self.store)), [self.folder])

    def test_surviving_phone_result_stops_duplicate_publication_on_another_mac(self):
        self.connect(phoneProcess=True)
        write_json(self.target, dict(status="published", id=self.key, version=1, sha256=self.manifest["sha256"]))
        with patch.object(self.store, "finish_meeting") as publish:
            report = phone_bridge.sync(self.store)
            publish.assert_not_called()
        self.assertEqual(report["imported"], 0)
        self.assertTrue(report["errors"])
        self.assertEqual(read_json(self.target)["status"], "published")

    def test_history_is_opt_in_and_confined_to_active_target(self):
        self.publish()
        self.connect()
        phone_bridge.sync(self.store)
        history = self.exchange / "results/history.json"
        self.assertFalse(history.exists())
        self.connect(phoneHistory=True)
        phone_bridge.sync(self.store)
        self.assertEqual(read_json(history)["meetings"][0]["title"], "Review")
        self.assertNotIn("Increase staffing", history.read_text())
        self.store.configure_destination("page_Elsewhere")
        phone_bridge.sync(self.store)
        self.assertFalse(read_json(history)["meetings"])
        history.write_text("broken")
        result = phone_bridge.sync(self.store)
        self.assertTrue(result["errors"])
        self.assertEqual(result["synced"], 1)

    def test_review_required_if_either_device_requests_it(self):
        self.connect(phoneProcess=True, review=True)
        write_json(self.incoming / "request.json", dict(self.manifest, review=False))
        with patch.object(self.store, "finish_meeting") as publish:
            phone_bridge.sync(self.store)
            publish.assert_called_once()
            new = self.store.folder(publish.call_args.args[0])
            self.assertTrue(preferences.pending_review(self.store, new))

    def test_no_pruning_before_expiry_recheck_or_on_partial_capture(self):
        self.publish()
        audio = self.folder / "audio.wav"
        audio.write_bytes(b"synthetic")
        pub = read_json(self.folder / "publication.json")
        completed = dt.datetime.fromisoformat(pub["completed_at"])
        today = completed + dt.timedelta(days=32)
        self.assertEqual(storage.prune(self.store, today)["files"], 0)
        preferences.save(self.store, dict(retentionDays=30))
        self.assertEqual(storage.prune(self.store, today)["files"], 0)
        write_json(self.folder / "publication.json", dict(pub, checked_at=today.isoformat()))
        write_json(self.folder / "recorder.json", dict(state="error"))
        self.assertEqual(storage.prune(self.store, today)["files"], 0)
        write_json(self.folder / "recorder.json", dict(state="stopped"))
        self.assertEqual(storage.prune(self.store, today)["files"], 1)
        self.assertFalse(audio.exists())
        for filename in ("notes.json", "publication.json", "transcript.json", "publication-manifest.json"):
            self.assertTrue((self.folder / filename).exists())

    def test_locked_cache_cannot_fall_back_to_plaintext(self):
        home = self.root / "private"
        vault = storage.Vault(home)
        vault.root.mkdir()
        home.symlink_to(vault.target, target_is_directory=True)
        self.assertEqual(control.handle(home, dict(operation="inspect")), {"volume": "locked"})
        with self.assertRaises(MeetingError):
            Store(home)
        with self.assertRaises(MeetingError):
            Store(vault.target)
        self.assertFalse(vault.target.exists())

    def test_vault_refuses_live_recording_without_moving_files(self):
        write_json(self.folder / "recorder.json", dict(state="recording", pid=os.getpid()))
        with patch.object(storage.Vault, "hdiutil") as hdi, self.assertRaises(MeetingError):
            storage.Vault(self.store.home).create("temporary test passphrase")
        hdi.assert_not_called()
        self.assertTrue(self.folder.is_dir())

    def test_drop_private_assets_when_receipt_belongs_to_prior_organization(self):
        self.publish()
        prefs = preferences.get(self.store)
        link = dict(id=self.key, sha256="a"*64, returns=True, process=False)
        result = phone_bridge.response(self.store, self.folder, link, dict(prefs, phoneReturns=True))
        self.assertEqual(result["status"], "published")
        self.store.configure_destination("page_Elsewhere")
        result = phone_bridge.response(self.store, self.folder, link, dict(prefs, phoneReturns=True))
        self.assertEqual(result["status"], "error")
        self.assertTrue({"notes", "url", "transcript"}.isdisjoint(result))


class PublicationIntegrity(Fixture):
    def test_saved_stage_is_bound_to_its_original_destination(self):
        receipt = self.store.receipt(self.mid, "page", "page_Original")
        self.assertEqual(receipt["parent_id"], "page_Test")
        self.store.configure_destination("page_New")
        with self.assertRaises(MeetingError):
            self.store.receipt(self.mid, "page", "page_Original")
        with patch("core.subprocess.Popen") as launch, self.assertRaises(MeetingError):
            self.store.finish_meeting(self.mid, retry=True)
        launch.assert_not_called()
        with self.assertRaises(MeetingError):
            workflow.command(self.store, self.folder)
        self.assertEqual(receipt, read_json(self.folder / "publication.json"))

    def test_legacy_parent_is_observed_before_reuse(self):
        self.publish()
        receipt = read_json(self.folder / "publication.json")
        receipt.pop("parent_id")
        write_json(self.folder / "publication.json", receipt)
        with self.assertRaises(MeetingError):
            self.store.publication(self.mid)
        missed = self.evidence()
        missed.pages["page_Fixture"][0]["parent"]["page_id"] = "page_Other"
        with patch("space_reader.run", return_value=(missed, {})), self.assertRaises(MeetingError):
            space_reader.confirm_original_parent(self.store, self.folder)
        self.assertEqual(receipt, read_json(self.folder / "publication.json"))
        with patch("space_reader.run", return_value=(self.evidence(), {})):
            space_reader.confirm_original_parent(self.store, self.folder)
        self.assertEqual(read_json(self.folder / "publication.json")["parent_id"], "page_Test")

    def test_duplicate_receipts_never_downgrade_complete_or_swap_references(self):
        self.publish()
        before = read_json(self.folder / "publication.json")
        self.assertEqual(self.store.receipt(self.mid, "page", "page_Fixture"), before)
        part = self.assets[0]
        self.assertEqual(self.store.receipt(self.mid, "asset", "page_Fixture", asset_name=part["name"],
                         reference="library-file:file0", sha256=part["sha256"], verified=True), before)
        self.assertEqual(self.store.receipt(self.mid, "complete", "page_Fixture", verified=True), before)
        for ref in ("library-file:other", "library-file:file1"):
            with self.assertRaises(MeetingError):
                self.store.receipt(self.mid, "asset", "page_Fixture", asset_name=part["name"],
                                   reference=ref, sha256=part["sha256"], verified=True)
        self.assertEqual(read_json(self.folder / "publication.json"), before)

    def test_reject_reused_receipt_for_different_digests_on_disk(self):
        self.publish()
        pub = read_json(self.folder / "publication.json")
        pub["assets"]["full-transcript.md"]["reference"] = "library-file:file0"
        with self.assertRaises(MeetingError):
            space_reader.assets(pub, read_json(self.folder / "publication-manifest.json"))

    def test_recheck_after_coordinator_crash_is_read_only(self):
        with patch.dict(os.environ, {"MEETING_NOTES_AUTOMATION_ID": self.mid}):
            self.publish()
        self.assertTrue(read_json(self.folder / "publication.json")["verification_pending"])
        self.assertFalse(assistant.snapshot(self.store)["meetings"][0]["verified"])
        self.assertFalse(phone_bridge.history(self.store)["meetings"])
        self.fake_turn()
        with patch("space_reader.run", return_value=(self.evidence(), {})), patch("workflow.publish") as publish:
            workflow.finish(self.store, self.mid, "token")
            publish.assert_not_called()
        self.assertTrue(assistant.snapshot(self.store)["meetings"][0]["verified"])
        self.assertEqual(self.store.job(self.folder, "finish")["state"], "complete")

    def test_parent_link_needs_exact_id_and_post_edit_readback(self):
        self.publish()
        for reason in ("prefix", "deleted", "edit", "blank"):
            evidence = self.evidence()
            if reason == "prefix":
                evidence.pages["page_Test"] = ({}, "[Different](https://chatgpt.com/space/page_Fixture123)")
            else:
                evidence.observe(dict(item=dict(type="mcp_tool_call", status="completed", server="codex_apps",
                    tool="chatgpt_space." + ("edit_page" if reason == "edit" else "read_page"),
                    result=dict(structured_content=dict(metadata={"page_id": "page_Fixture",
                        "deleted_at": "yesterday" if reason == "deleted" else None}, content=dict(blocks=[]))))))
            with patch("space_reader.run", return_value=(evidence, {})):
                self.assertFalse(space_reader.verify(self.store, self.mid), reason)

    def test_revision_saved_just_before_disconnect_is_not_discarded(self):
        self.review()
        def publish(store, folder, progress):
            self.save()
            raise workflow.TemporaryConnectionError("Disconnected")
        with patch("workflow.publish", side_effect=publish) as send, patch("workflow.time.sleep") as wait:
            workflow.publish_with_retries(self.store, self.folder, Mock())
            self.assertEqual(send.call_count, 1)
            wait.assert_not_called()

    def test_empty_parent_can_connect_with_confirmed_write_access(self):
        evidence = space_reader.Readback()
        evidence.observe(dict(item=dict(type="mcp_tool_call", status="completed", server="codex_apps", tool="read_page",
            result=dict(structured_content=dict(metadata={"page_id": "page_New", "access": {"can_write": True}},
                                               content=dict(blocks=[]))))))
        with patch("space_reader.run", return_value=(evidence, {})):
            control.handle(self.store.home, dict(operation="destination", page="https://chatgpt.com/space/page_New"))
        self.assertEqual(self.store.configuration()["meetings_page_id"], "page_New")

    def test_explicit_denied_file_cannot_be_restored_by_legacy_timestamp(self):
        self.publish()
        receipt = read_json(self.folder / "publication.json")
        manifest = read_json(self.folder / "publication-manifest.json")
        asset = receipt["assets"]["full-transcript.md"]
        asset.pop("file_access_confirmed")
        self.assertEqual(len(space_reader.assets(receipt, manifest)), 2)
        asset["file_access_confirmed"] = False
        with self.assertRaises(MeetingError):
            space_reader.assets(receipt, manifest)

    def test_real_links_and_latest_successful_attachment_inspection_required(self):
        self.publish()
        for tool, ref in (("read_page_reference", "library-file:file1"), ("inspect_page_reference", "library-file:file0")):
            for failure in ("unlinked", "failed", "blank"):
                evidence = self.evidence()
                child, body = evidence.pages["page_Fixture"]
                if failure == "unlinked":
                    body = body.replace("](" + ref, "] (" + ref)
                else:
                    evidence.observe(dict(item=dict(server="codex_apps", type="mcp_tool_call", tool=tool,
                        status="failed" if failure == "failed" else "completed",
                        arguments=dict(page_id="page_Fixture", reference=ref), result={})))
                evidence.pages["page_Fixture"] = child, body
                with patch("space_reader.run", return_value=(evidence, {})):
                    self.assertFalse(space_reader.verify(self.store, self.mid), (tool, failure))
        verified = self.evidence()
        verified.observe(dict(item=dict(server="codex_apps", type="mcp_tool_call", tool="inspect_page_reference",
            status="completed", result=dict(structured_content=dict(page_id="page_Fixture", reference="library-file:part2",
                                              metadata_available=True, byte_size=44)))))
        self.assertEqual(len(verified.files), 3)
        with patch("space_reader.run", return_value=(verified, {})):
            self.assertTrue(space_reader.verify(self.store, self.mid))

    def test_legacy_complete_is_not_verified_after_changing_destination(self):
        self.publish()
        receipt = read_json(self.folder / "publication.json")
        receipt.pop("parent_id")
        write_json(self.folder / "publication.json", receipt)
        self.store.configure_destination("page_New")
        row = assistant.rows_for(self.store, self.folder)[0]
        self.assertFalse(row["verified"])
        self.assertEqual(row["state"], "Check Spaces")

    def test_surviving_publisher_keeps_original_destination_and_approved_draft(self):
        revision = self.review()
        write_json(self.folder / "approval.json", dict(transcript_revision=self.transcript["revision"],
                   notes_revision=revision, destination="page_Test"))
        for state in ("running", "error"):
            write_json(self.folder / "finish-job.json", dict(state=state, started_epoch=0, pid=-1, codex_pid=os.getpid()))
            self.assertEqual(self.store.job(self.folder, "finish")["state"], "running")
            with self.assertRaises(MeetingError):
                self.store.configure_destination("page_Changed")
            with self.assertRaises(MeetingError):
                self.save()
            with self.assertRaises(MeetingError):
                storage.ensure_idle(self.store, detector=False)
        self.assertEqual(self.store.configuration()["meetings_page_id"], "page_Test")
        write_json(self.folder / "finish-job.json", dict(state="running", started_epoch=0, pid=-1, codex_pid=-1))
        self.assertEqual(self.store.job(self.folder, "finish")["state"], "error")
        self.store.configure_destination("page_Changed")
        with patch.dict(os.environ, {"MEETING_NOTES_AUTOMATION_ID": self.mid, "MEETING_NOTES_AUTOMATION_PARENT": "page_Test"}):
            with self.assertRaises(MeetingError):
                dispatch(self.store, "meeting_status", {"meeting_id": self.mid})
            with self.assertRaises(MeetingError):
                self.store.check_destination({})

    def test_damaged_links_never_allow_audio_removal_or_phone_export(self):
        with self.assertRaises(MeetingError):
            self.store.receipt(self.mid, "page", "page_Test")
        self.publish()
        pub = read_json(self.folder / "publication.json")
        today = dt.datetime.fromisoformat(pub["completed_at"]) + dt.timedelta(days=33)
        audio = self.folder / "audio.wav"
        audio.write_bytes(b"synthetic")
        preferences.save(self.store, {"retentionDays": 30})
        for changes in (dict(page_url="https://chatgpt.com/space/page_Different"),
                        dict(page_id="page_Test", page_url="https://chatgpt.com/space/page_Test"),
                        dict(page_id=None), dict(check_error="Unavailable"), dict(verification_pending=True)):
            write_json(self.folder / "publication.json", dict(pub, checked_at=today.isoformat(), **changes))
            self.assertFalse(assistant.rows_for(self.store, self.folder)[0]["verified"])
            self.assertFalse(phone_bridge.history(self.store)["meetings"])
            self.assertEqual(storage.prune(self.store, today)["files"], 0)
            self.assertTrue(audio.is_file())
