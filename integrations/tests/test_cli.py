import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
COMMAND = ROOT / "bin/validate-integrations"


class SubmissionChecks(unittest.TestCase):
    def test_external_submission(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "submission.json"
            original = (ROOT / "integrations/intercom.json").read_text()
            path.write_text(original)
            result = subprocess.run([COMMAND, path], cwd=directory, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            conflict = json.loads(original)
            conflict["categories"][0]["name"] = "Different"
            for content, reason in [
                ("{", "line 1"),
                ('{"name":"a","name":"b"}', "Duplicate"),
                (original.replace('"schema_version": 1', '"schema_version": 2'), "schema_version"),
                (json.dumps(conflict), "Conflicting category"),
            ]:
                with self.subTest(reason=reason):
                    path.write_text(content)
                    result = subprocess.run([COMMAND, path], capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(path.name, result.stderr)
                    self.assertIn(reason, result.stderr)
                    self.assertNotIn("Traceback", result.stderr)
