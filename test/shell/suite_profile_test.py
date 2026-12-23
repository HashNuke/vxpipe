import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class SuiteProfileTest(unittest.TestCase):
    def test_expanded_names_and_exclusions_survive_the_formatter(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "events"
            subprocess.run(
                [
                    "elixir",
                    "-r",
                    "scripts/bench/suite/timing.exs",
                    "-e",
                    """
ExUnit.start(formatters: [Vxpipe.TestTiming], seed: 125, exclude: [:integration])
defmodule SampleTest do
  use ExUnit.Case, async: true
  for x <- [:left, :right] do
    test "case #{x}", do: :ok
  end
  @tag :integration
  test "excluded", do: flunk()
end
""",
                ],
                cwd=ROOT,
                env=dict(os.environ, VXPIPE_TIMINGS=str(log)),
                check=True,
            )
            events = [json.loads(row) for row in log.read_text().splitlines()]
            cases = [row for row in events if row["kind"] == "test"]
            self.assertEqual(
                {row["name"]: row["outcome"] for row in cases},
                {
                    "test case left": "passed",
                    "test case right": "passed",
                    "test excluded": "excluded",
                },
            )
            self.assertEqual(events[0]["seed"], 125)
            self.assertEqual(events[-1]["kind"], "finish")
            self.assertEqual(events[-1]["count"], 3)

    def test_incomplete_profiles_cannot_pass_even_after_successful_command(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.fake_elixir(tmp, 0)
            result = subprocess.run(
                ["bin/profile-tests", tmp + "/out"],
                cwd=ROOT,
                env=dict(os.environ, PATH=tmp + ":" + os.environ["PATH"]),
                capture_output=True,
                check=False,
                text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("incomplete", result.stderr)

    def test_preserves_failed_exit_status(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.fake_elixir(tmp, 17)
            result = subprocess.run(
                ["bin/profile-tests", tmp + "/out"],
                cwd=ROOT,
                env=dict(os.environ, PATH=tmp + ":" + os.environ["PATH"]),
                capture_output=True,
                check=False,
                text=True,
            )
            self.assertEqual(result.returncode, 17)

    def fake_elixir(self, tmp, code):
        script = Path(tmp) / "elixir"
        script.write_text(f"#!/bin/sh\nexit {code}\n")
        script.chmod(0o755)

    def test_overlap_requires_stable_nonempty_hits_and_ordered_assertions(self):
        import runpy

        compare = runpy.run_path(str(ROOT / "scripts/bench/suite/overlap.py"))[
            "compare"
        ]
        hits = {
            "small": [1],
            "same": [1],
            "larger": [1, 2],
            "reordered": [1, 3],
            "unstable": [1],
            "outside": [],
            "short": [1, 2, 3],
        }
        checks = {name: ["a", "a", "b"] for name in hits}
        checks.update(reordered=["a", "b", "a"], short=["a", "b"])
        report = compare(hits, dict(hits, unstable=[1, 4]), checks)
        self.assertEqual(report["unstable"], ["unstable"])
        self.assertEqual(report["empty"], ["outside"])
        self.assertEqual(
            set(map(tuple, report["review"])),
            {
                ("small", "same"),
                ("same", "small"),
                ("small", "larger"),
                ("same", "larger"),
            },
        )
        with self.assertRaises(ValueError):
            compare(hits, {}, checks)

    def test_scan_distinguishes_setup_tags_and_generated_parameters(self):
        with tempfile.TemporaryDirectory() as tmp:
            sample = Path(tmp) / "sample_test.exs"
            sample.write_text("""
defmodule Sample do
  use ExUnit.Case
  @tag rate: 8000
  test "a", do: assert(ready?())
  @tag frame: 480
  test "b", do: assert(ready?())
  for mode <- [:early, :late] do
    test "case #{mode}", do: assert(ready?(unquote(mode)))
  end
  test "via helper", do: check_result()
end
""")
            result = subprocess.check_output(
                ["elixir", "scripts/bench/suite/scan.exs", str(sample)],
                cwd=ROOT,
                text=True,
            )
            rows = list(map(json.loads, result.splitlines()))
            self.assertEqual(len(rows), 4)
            self.assertEqual(rows[0]["body"], rows[1]["body"])
            self.assertNotEqual(rows[0]["tags"], rows[1]["tags"])
            self.assertIn("late", rows[2]["parameters"])
            self.assertEqual(rows[3]["checks"], [])

    def test_pilot_rejects_missing_failures_and_duplicates(self):
        import runpy

        read = runpy.run_path(str(ROOT / "scripts/bench/suite/overlap.py"))[
            "read_pilot"
        ]
        start = {"path": "suite", "expected": ["x", "y"], "modules": ["Example"]}
        x = {"name": "x", "line": 2, "hits": ["Example:1"], "us": 1}
        y = dict(x, name="y")
        done = {"stats": {"failures": 0, "total": 2}}
        for rows in (
            [start, x, y],
            [start, x, done],
            [start, x, x, done],
            [start, x, y, {"stats": {"failures": 1, "total": 2}}],
        ):
            with self.assertRaises(ValueError):
                read(rows)
        self.assertEqual(read([start, x, y, done])[1]["y"], y)
