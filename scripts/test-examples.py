"""Run the example tools on temporary files, without Blender or local assets."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ExampleTools(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "local").mkdir()
        shutil.copy(ROOT / "Makefile", self.root)
        shutil.copytree(ROOT / "examples", self.root / "examples")
        shutil.copytree(ROOT / "scripts", self.root / "scripts")

    def make(self, *targets):
        subprocess.run(
            ["make", "-j4", *targets], cwd=self.root, check=True, stdout=subprocess.PIPE
        )

    def test_plain_pair_is_built_once_when_missing_or_stale(self):
        blend = self.root / "local/plain-base.blend"
        blend.touch()
        glb = blend.with_suffix(".glb")
        reference = blend.with_suffix(".json")
        blender = self.root / "stub"
        blender.write_text(
            "#!/bin/sh\n"
            "echo export >> calls\n"
            "touch local/plain-base.glb local/plain-base.json\n"
        )
        blender.chmod(0o700)

        def check(exports):
            self.make("BLENDER=./stub", "plain-base", "local/plain-base.glb", "local/plain-base.json")
            self.assertEqual((self.root / "calls").read_text().splitlines(), ["export"] * exports)
            self.assertTrue(glb.exists() and reference.exists())

        check(1)
        check(1)
        reference.unlink()
        check(2)
        glb.unlink()
        check(3)
        os.utime(reference, (1, 1))
        check(4)
        os.utime(glb, (1, 1))
        check(5)

    def test_local_copies_survive_template_changes(self):
        for example, expected in [
            ("lily-reference.qr", 'load_mesh("../local/lily.glb")'),
            ("lily-fringe.qr", "fn isolated("),
        ]:
            target = f"local/{example}"
            self.make(target)
            copy = self.root / target
            self.assertIn(expected, copy.read_text())
            self.assertEqual(copy.read_text().count("fn main("), 1)
            copy.write_text("edited")
            (self.root / "examples" / example).touch()
            self.make(target)
            self.assertEqual(copy.read_text(), "edited")

    def test_template_mismatch_leaves_no_output(self):
        for mode, example in [
            ("dressed", "lily-reference.qr"),
            ("overlay", "lily-fringe.qr"),
            ("bangs-only", "lily-bangs.qr"),
        ]:
            template = (ROOT / "examples" / example).read_text()
            commented = "".join("// " + line for line in template.splitlines(keepends=True))
            for source, message in [
                ("", "Expected one occurrence"),
                (template * 2, "Expected one occurrence"),
                (commented, "at the start of a code line"),
            ]:
                (self.root / "input").write_text(source)
                result = subprocess.run(
                    [sys.executable, "scripts/prepare-example.py", mode, "input", "result"],
                    cwd=self.root, stderr=subprocess.PIPE, text=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertFalse((self.root / "result").exists())

    def test_only_the_base_expression_is_removed(self):
        example = self.root / "examples/lily-bangs.qr"
        extra = 'load_mesh("other.glb"),'
        example.write_text(example.read_text().replace("temple(dome, -1)", extra + " temple(dome, -1)"))
        target = "output/lily-bangs-only.qr"
        self.make(target)
        source = (self.root / target).read_text()
        self.assertNotIn("lily-bangs-base.glb", source)
        self.assertIn(extra, source)
        self.assertEqual(source.count(".rotate_y(turn)"), 14)


if __name__ == "__main__":
    unittest.main()
