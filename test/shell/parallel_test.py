import os
import re
import subprocess
import tempfile
import unittest
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class ParallelTest(unittest.TestCase):
    def test_assigns_every_file_once_and_propagates_worker_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            for cmd in ("mix", "elixir"):
                stub = directory / cmd
                stub.write_text("""#!/bin/sh
echo "$PWD $MIX_TEST_PARTITION $*" > "$LOG/$(basename "$TMPDIR").log"
if [ "$MIX_TEST_PARTITION" = 2 ]; then exit 19; fi
""")
                stub.chmod(0o755)
            result = subprocess.run(
                ["bin/test-parallel"], cwd=ROOT, capture_output=True, text=True,
                env=dict(os.environ, PATH=tmp + ":" + os.environ["PATH"], LOG=tmp),
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("engine-2", result.stdout + result.stderr)
            workflow = (ROOT / ".github/workflows/ci.yml").read_text()
            matrix = re.search(r"^ +group: \[([^\]]+)\]", workflow, re.M)
            self.assertIsNotNone(matrix)
            groups = []
            actual = Counter()
            for log in directory.glob("*.log"):
                args = log.read_text().split()
                if "test" not in args:
                    continue
                groups.append(log.stem)
                cwd = Path(args[0])
                if "--partitions" in args:
                    total = int(args[args.index("--partitions") + 1])
                    files = sorted((cwd / "test").rglob("*_test.exs"))
                    actual.update(files[int(args[1]) - 1::total])
                else:
                    for arg in args[args.index("test") + 1:]:
                        path = cwd / arg
                        if path.is_dir():
                            actual.update(path.rglob("*_test.exs"))
                        elif arg.endswith("_test.exs"):
                            actual[path] += 1
            self.assertEqual(actual, Counter(ROOT.glob("apps/*/test/**/*_test.exs")))
            self.assertCountEqual(matrix.group(1).split(", "), ["quality", *groups])


if __name__ == "__main__":
    unittest.main()
