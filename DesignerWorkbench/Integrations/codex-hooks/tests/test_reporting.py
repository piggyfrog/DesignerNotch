import contextlib
import concurrent.futures
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).parents[1] / "report_event.py"
spec = importlib.util.spec_from_file_location("report", SCRIPT)
report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report)

class ReportingTests(unittest.TestCase):
    def test_sensitive_fields_never_persisted(self):
        with tempfile.TemporaryDirectory() as folder:
            original = {"hook_event_name":"UserPromptSubmit", "session_id":"test-session", "turn_id":"turn-1", "prompt":"PRIVATE_PROMPT", "transcript_path":"/private/history.jsonl", "cwd":"/private/project", "tool_input":{"secret":"SECRET_TOKEN"}}
            destination = report.publish(original, folder)
            raw = destination.read_text()
            self.assertEqual(set(json.loads(raw)), {"schema","source","sessionID","turnID","event","receivedAt"})
            for secret in ["PRIVATE_PROMPT","history.jsonl","/private/project","SECRET_TOKEN"]:
                self.assertNotIn(secret, raw)
            self.assertEqual(destination.stat().st_mode & 0o777, 0o600)
    def test_path_injection_and_unknown_events_ignored(self):
        with tempfile.TemporaryDirectory() as folder:
            for payload in [{"hook_event_name":"Stop","session_id":"../../escape"},{"hook_event_name":"invented","session_id":"safe"}]:
                self.assertIsNone(report.publish(payload, folder))
            self.assertEqual(list(Path(folder).iterdir()), [])
    def test_same_turn_updates_atomically(self):
        with tempfile.TemporaryDirectory() as folder:
            base = {"session_id":"safe", "turn_id":"turn-1"}
            a = report.publish(dict(base,hook_event_name="UserPromptSubmit"),folder)
            b = report.publish(dict(base,hook_event_name="Stop"),folder)
            self.assertEqual(a,b)
            self.assertEqual(json.loads(b.read_text())["event"],"Stop")
            self.assertEqual(len(list(b.parent.glob("*.json"))),1)
    def test_invalid_input_succeeds_without_context_or_side_effects(self):
        with tempfile.TemporaryDirectory() as folder:
            result = subprocess.run(["/usr/bin/python3",str(SCRIPT),"--data-root",folder],input=b"PRIVATE malformed input",capture_output=True,check=True)
            self.assertEqual(result.stdout,b"{}\n")
            self.assertEqual(result.stderr,b"")
            self.assertEqual(list(Path(folder).iterdir()),[])

    def test_missing_configuration_never_blocks_a_task(self):
        result = subprocess.run(["/usr/bin/python3",str(SCRIPT)],input=b"{}",capture_output=True,check=True)
        self.assertEqual(result.stdout,b"{}\n")
        self.assertEqual(result.stderr,b"")
    def test_event_directory_symlink_not_followed(self):
        with tempfile.TemporaryDirectory() as folder, tempfile.TemporaryDirectory() as outside:
            (Path(folder)/"CodexEvents").symlink_to(outside,target_is_directory=True)
            self.assertIsNone(report.publish({"hook_event_name":"Stop","session_id":"safe"},folder))
            self.assertEqual(list(Path(outside).iterdir()),[])

    def test_many_turns_share_one_session_snapshot(self):
        with tempfile.TemporaryDirectory() as folder:
            for number in range(30):
                report.publish({"hook_event_name":"Stop", "session_id":"same-session", "turn_id":f"turn-{number}"},folder)
            files=list((Path(folder)/"CodexEvents").glob("*.json"))
            self.assertEqual(len(files),1)
            self.assertEqual(json.loads(files[0].read_text())["turnID"],"turn-29")
    def test_parallel_reporters_leave_a_complete_snapshot(self):
        with tempfile.TemporaryDirectory() as folder:
            def write(number):
                return report.publish({"hook_event_name":"PreToolUse", "session_id":"same-session", "turn_id":f"turn-{number}"},folder)
            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
                results=list(pool.map(write,range(24)))
            self.assertEqual(len(set(results)),1)
            record=json.loads(results[0].read_text())
            self.assertEqual(record["sessionID"],"same-session")
            self.assertEqual(record["event"],"PreToolUse")
            self.assertFalse(list((Path(folder)/"CodexEvents").glob(".event-*")))

if __name__ == "__main__":unittest.main()
