import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
NAME = "vxpipe-flow-editor"


class Publication(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.site = Path(temporary.name)
        self.source = self.site / "source" / NAME
        shutil.copytree(ROOT / "skills" / NAME, self.source)
        self.assets = self.site / "public/.well-known/agent-skills"
        self.assets.mkdir(parents=True)
        self.index = self.assets / "index.json"
        self.docs = self.site / "src/content/docs/en/docs/skills.md"

    def publish(self, version, ok=True):
        (self.source / "VERSION").write_text(version)
        result = subprocess.run(["python3", ROOT / "bin/publish-skills", self.source, self.site],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, ok, result.stderr)

    def test_promote(self):
        self.publish("1.2.0")
        original = self.index.read_bytes()
        record = json.loads(original)
        self.assertEqual(record["$schema"], "https://schemas.agentskills.io/discovery/0.2.0/schema.json")
        entry, = record["skills"]
        self.assertEqual(entry["type"], "archive")
        self.assertEqual(entry["name"], NAME)
        archive = self.site / "public" / entry["url"].lstrip("/")
        first = archive.read_bytes()
        self.assertEqual(entry["digest"], "sha256:" + hashlib.sha256(first).hexdigest())
        with tarfile.open(archive) as tar:
            self.assertEqual(set(tar.getnames()), {str(f.relative_to(self.source)) for f in self.source.rglob("*")
                                                   if f.is_file() and f.name != "VERSION"})
        self.publish("1.2.0")
        self.assertEqual(original, self.index.read_bytes())
        with (self.source / "SKILL.md").open("a") as source:
            source.write("\nNew release\n")
        self.publish("1.2.0", False)
        self.assertEqual(original, self.index.read_bytes())
        self.publish("1.10.0")
        self.assertEqual(first, archive.read_bytes())
        self.assertIn("1.10.0.tar.gz", self.docs.read_text())
        self.assertIn("1.10.0.tar.gz", self.index.read_text())
        stable = self.index.read_bytes()
        self.publish("1.9.0", False)
        (self.assets / f"{NAME}-2.0.0.tar.gz").mkdir()
        self.publish("2.0.0", False)
        self.assertEqual(stable, self.index.read_bytes())

    def test_preservation_and_unsafe_input(self):
        self.publish("1.0.0")
        index = json.loads(self.index.read_text())
        other = dict(index["skills"][0], name="another")
        index["skills"].append(other)
        self.index.write_text(json.dumps(index))
        self.publish("1.1.0")
        self.assertIn(other, json.loads(self.index.read_text())["skills"])
        previous = self.index.read_bytes()
        (self.source / "scripts/link").symlink_to(self.index)
        self.publish("2.0.0", False)
        self.assertEqual(previous, self.index.read_bytes())

    def test_missing_indexed_release_cannot_be_substituted(self):
        self.publish("1.0.0")
        previous = self.index.read_bytes()
        (self.assets / f"{NAME}-1.0.0.tar.gz").unlink()
        (self.source / "scripts/bind_prompt.py").write_text("# changed")
        self.publish("1.0.0", False)
        self.assertEqual(previous, self.index.read_bytes())

    def test_missing_helper(self):
        (self.source / "scripts/bind_prompt.py").unlink()
        self.publish("1.0.0", False)

    def test_output_link(self):
        parent = self.assets.parent
        target = self.site / "other"
        parent.rename(target)
        parent.symlink_to(target)
        self.publish("1.0.0", False)
        self.assertFalse(self.index.exists())

    def test_keep_existing_rules(self):
        for file in ("_headers", "_redirects"):
            (self.site / "public" / file).write_text("# site rule\n")
        self.publish("1.0.0")
        self.publish("1.1.0")
        for file in ("_headers", "_redirects"):
            self.assertTrue((self.site / "public" / file).read_text().startswith("# site rule\n"))

    def test_release_gates(self):
        workflow = (ROOT / ".github/workflows/docs.yml").read_text()
        self.assertIn("'skills/**'", workflow)
        commands = ["npm run docs:import", "../source/bin/publish-skills", "npm run build",
                    "cmp public/.well-known", "git add --", "git push origin HEAD:main"]
        positions = [workflow.index(command) for command in commands]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("public/.well-known/agent-skills public/_headers public/_redirects", workflow)

    def test_refuses_linked_public_files(self):
        for file in ("_headers", "_redirects", ".well-known/agent-skills/index.json"):
            path = self.site / "public" / file
            path.symlink_to(self.source / "SKILL.md")
            self.publish("1.0.0", False)
            self.assertTrue(path.is_symlink())
            path.unlink()

    def test_missing_pinned_release_blocks_promotion(self):
        self.publish("1.0.0")
        previous = self.index.read_bytes()
        (self.assets / f"{NAME}-1.0.0.tar.gz").unlink()
        self.publish("1.1.0", False)
        self.assertEqual(self.index.read_bytes(), previous)

    def test_docs_revalidate_but_pins_are_immutable(self):
        self.publish("1.0.0")
        rules = (self.site / "public/_headers").read_text()
        self.assertIn("/en/docs/skills/\n  Cache-Control: no-cache", rules)
        self.assertIn("index.json\n  Cache-Control: no-cache", rules)
        self.assertIn("1.0.0.tar.gz\n  Cache-Control: public, max-age=31536000, immutable", rules)
