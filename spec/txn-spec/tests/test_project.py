"""Avoid stale evidence when layout or supposedly identical profiles change."""
from pathlib import Path
import tempfile
import unittest

from tools.project import fingerprints


class ProjectTests(unittest.TestCase):
    def test_new_models_and_changed_bounds_invalidate_inputs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "models").mkdir()
            (root / "cases").mkdir()
            case = root / "cases/example.qnt"
            case.write_text("KEYS = Set(1, 2)")
            before = fingerprints(root)
            case.write_text("KEYS = Set(1)")
            (root / "models/new_protocol.qnt").write_text("new behavior")
            after = fingerprints(root)
            self.assertNotEqual(before["cases/example.qnt"], after["cases/example.qnt"])
            self.assertIn("models/new_protocol.qnt", after)
            (root / "artifacts").mkdir()
            (root / "artifacts/report.json").write_text("generated output")
            self.assertEqual(after, fingerprints(root))
