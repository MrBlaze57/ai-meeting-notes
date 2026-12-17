"""Deterministic fixtures. Never invoke a host, calendar, recording or live publication."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

SERVER = Path(__file__).resolve().parents[1] / "plugins/ai-meeting-notes/server"
sys.path.insert(0, str(SERVER))
import assistant
from core import MeetingError, Store, read_json, write_json
from workflow import TemporaryConnectionError, publish, publish_with_retries


class AssistantTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.store = Store(tmp.name)
        self.folder, meta = self.store.create("Design", "in_person")
        self.mid = meta["id"]
        result = self.store.put_transcript(self.folder, [{"text": "Send the design", "start": 23}], "fixture")
        notes = dict(summary=[dict(text="Review", evidence=[0])], decisions=[], topics=[], open_questions=[],
                     uncertainties=[], actions=[dict(owner=None, task="Send", due_date=None, evidence=[0])])
        self.store.save_notes(self.mid, result["revision"], notes)

    def test_local_task_changes_survive_reload_without_changing_notes(self):
        original = (self.folder / "notes.json").read_bytes()
        row = assistant.snapshot(self.store)["actions"][0]
        self.assertEqual(row["seconds"], 23)
        self.assertIsNone(row["owner"])
        self.assertIsNone(row["due"])
        assistant.update_task(self.store, dict(row, done=True, priority="High"))
        task = assistant.snapshot(self.store)["actions"][0]
        self.assertTrue(task["done"])
        self.assertEqual(task["priority"], "High")
        self.assertEqual((self.folder / "notes.json").read_bytes(), original)
        self.store.put_transcript(self.folder, [{"text": "Changed transcript."}], "fixture")
        self.assertFalse(assistant.snapshot(self.store)["actions"])
        with self.assertRaises(MeetingError):
            assistant.update_task(self.store, row)

    def test_current_receipts_required(self):
        self.store.configure_destination("page_Library")
        notes = read_json(self.folder / "notes.json")
        path = self.folder / "publication.json"
        pub = dict(state="complete", page_id="page_example", page_url="https://chatgpt.com/space/page_example",
                   notes_revision=notes["revision"], transcript_revision="obsolete")
        write_json(path, dict(pub, parent_id="page_Library"))
        self.assertFalse(assistant.snapshot(self.store)["meetings"][0]["verified"])
        pub["transcript_revision"] = notes["transcript_revision"]
        write_json(path, pub)
        unbound = assistant.snapshot(self.store)["meetings"][0]
        self.assertFalse(unbound["verified"])
        self.assertEqual(unbound["state"], "Check Spaces")
        write_json(path, dict(pub, parent_id="page_Library"))
        self.assertTrue(assistant.snapshot(self.store)["meetings"][0]["verified"])

    def test_isolates_damaged_entries(self):
        folder, _ = self.store.create("Broken", "import")
        (folder / "notes.json").write_text("{")
        data = assistant.snapshot(self.store)
        self.assertEqual(len(data["actions"]), 1)
        self.assertIn("Check local files", [m["state"] for m in data["meetings"]])

    def test_import_is_local_until_confirmed(self):
        path = self.store.home / "phone.txt"
        path.write_text("Shared by phone")
        with patch("core.subprocess.Popen") as worker:
            result = assistant.handle(self.store, dict(operation="import", path=str(path)))
        worker.assert_not_called()
        row = next(m for m in result["meetings"] if m["title"] == "phone")
        self.assertTrue(row["retry"])
        self.assertFalse(row["verified"])

    def test_do_not_resume_live_or_incomplete_capture(self):
        path = self.folder / "recorder.json"
        receipt = dict(state="recording", pid=os.getpid(), tracks={"microphone": dict(file="microphone.caf", frames=3)})
        write_json(path, receipt)
        self.assertFalse(assistant.snapshot(self.store)["meetings"][0]["retry"])
        write_json(path, dict(receipt, pid=99999999))
        with self.assertRaises(MeetingError):
            self.store.finish_meeting(self.mid, retry=True)
        (self.folder / "microphone.caf").write_bytes(b"retained")
        self.assertTrue(assistant.snapshot(self.store)["meetings"][0]["partial"])
        with patch("core.subprocess.Popen", return_value=Mock(pid=os.getpid())) as worker:
            self.store.finish_meeting(self.mid, retry=True)
            self.store.finish_meeting(self.mid, retry=True)
        self.assertEqual(worker.call_count, 1)
        self.assertEqual(read_json(path)["state"], "error")
        self.assertEqual(read_json(self.folder / "interrupted-recorder.json")["state"], "recording")

    def test_question_scope_and_references(self):
        other, _ = self.store.create("Other", "import")
        self.store.put_transcript(other, [dict(text="private second meeting")], "fixture")
        def run(cmd, **kwargs):
            self.assertIn("shell_tool", cmd)
            self.assertIn("read-only", cmd)
            self.assertNotIn("private second meeting", kwargs["input"])
            self.assertNotIn("Send the design", str(cmd))
            write_json(Path(cmd[cmd.index("-o")+1]), dict(answer="Send it", references=[1, 1]))
            return Mock(returncode=0)
        with patch("assistant.shutil.which", return_value="codex"), patch("assistant.subprocess.run", side_effect=run):
            response = assistant.ask(self.store, dict(question="What is next?", meeting=self.mid))
        self.assertEqual(len(response["citations"]), 1)
        self.assertEqual(response["citations"][0]["quote"], "Send the design")
        self.assertEqual(response["citations"][0]["seconds"], 23)
        self.assertEqual(len(assistant.sources(self.store, "All")[0]), 2)

    def test_relaunch_retains_interrupted_audio_locally_only(self):
        path = self.folder / "recorder.json"
        write_json(path, dict(state="recording", pid=99999999, tracks={"microphone": dict(file="microphone.caf", frames=2)}))
        (self.folder / "microphone.caf").write_bytes(b"retained")
        (self.folder / "AUTO-PROCESS").touch()
        with patch("core.subprocess.Popen") as launch:
            self.store.resume_pending()
            self.store.resume_pending()
        launch.assert_not_called()
        self.assertEqual(read_json(path)["state"], "error")
        self.assertEqual((self.folder / "microphone.caf").read_bytes(), b"retained")
        self.assertEqual(read_json(self.folder / "interrupted-recorder.json")["state"], "recording")

    def test_unknown_references_rejected(self):
        def run(cmd, **kwargs):
            write_json(Path(cmd[cmd.index("-o")+1]), dict(answer="Not grounded", references=[-1]))
            return Mock(returncode=0)
        with patch("assistant.shutil.which", return_value="codex"), patch("assistant.subprocess.run", side_effect=run):
            with self.assertRaises(MeetingError):
                assistant.ask(self.store, dict(question="Question"))

    def test_only_temporary_failures_are_retried_and_bounded(self):
        with patch("workflow.time.sleep") as sleep, patch("workflow.publish", side_effect=TemporaryConnectionError()) as publish:
            with self.assertRaises(TemporaryConnectionError):
                publish_with_retries(self.store, self.folder, Mock())
            self.assertEqual(publish.call_count, 3)
            self.assertEqual([c.args[0] for c in sleep.call_args_list], [10, 30])
        with patch("workflow.publish", side_effect=MeetingError("Sign in")) as publish:
            with self.assertRaises(MeetingError):
                publish_with_retries(self.store, self.folder, Mock())
            self.assertEqual(publish.call_count, 1)

    def test_network_failure_after_possible_remote_write_needs_review(self):
        for name in ("read_page", "create_page", "chatgpt_space.edit_page", "write_page_reference"):
            with self.subTest(tool=name):
                proc = Mock(pid=1)
                proc.stdout = [json.dumps({"type": "item.started", "item": {"type": "mcp_tool_call", "tool": name}}),
                               json.dumps({"type": "turn.failed", "error": {"message": "connection reset by peer"}})]
                proc.wait.return_value = 1
                proc.poll.return_value = 1
                with patch("workflow.command", return_value=["fixture"]), patch("workflow.subprocess.Popen", return_value=proc):
                    with self.assertRaises(MeetingError) as error:
                        publish(self.store, self.folder, Mock())
                self.assertEqual(isinstance(error.exception, TemporaryConnectionError), name == "read_page")
