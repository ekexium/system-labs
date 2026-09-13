"""Regression checks for missed source drift and concealed semantic changes."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from tools import maintain


class MaintenanceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.tree = Path(self.tmp.name)
        (self.tree / "txn").mkdir()
        self.file = self.tree / "txn/prewrite.rs"
        self.file.write_text("fn prewrite() { check_rollback(); }\n#[cfg(test)]\nmod tests {}\n")
        self.manifest = {"repos": {"tikv": {"commit": "a" * 40, "watch": ["txn"],
            "inventory": maintain.inventory(self.tree, ["txn"])}}, "anchors": [
            {"repo": "tikv", "path": "txn/prewrite.rs", "actions": ["prewrite"],
             "properties": ["locksRespectDecisions"]}]}

    def tearDown(self):
        self.tmp.cleanup()

    def scan(self):
        return maintain.scan(self.manifest, "tikv", self.tree, "b" * 40)

    def test_unchanged_is_clean(self):
        self.assertEqual(self.scan()["status"], "CLEAN")

    def test_removed_guard_routes_to_property(self):
        self.file.write_text(self.file.read_text().replace("check_rollback();", ""))
        r = self.scan()
        self.assertEqual(r["status"], "IMPACTED")
        self.assertEqual(r["changes"][0]["anchors"][0]["properties"], ["locksRespectDecisions"])

    def test_unmapped_change_is_not_clean(self):
        (self.tree / "txn/new_path.rs").write_text("fn new_commit_path() {}")
        self.assertEqual(self.scan()["status"], "UNMAPPED_CHANGE")

    def test_inline_test_change_does_not_demand_spec_change(self):
        self.file.write_text(self.file.read_text().replace("mod tests {}", "mod tests { fn regression() {} }"))
        r = self.scan()
        self.assertEqual(r["status"], "CLEAN")
        self.assertEqual(r["changes"][0]["classification"], "test_only")

    def test_baseline_cannot_hide_an_unreviewed_change(self):
        self.manifest["repos"]["tikv"]["github"] = "tikv/tikv"
        (self.tree / "config").mkdir()
        (self.tree / "models").mkdir()
        (self.tree / "config/sources.json").write_text(json.dumps(self.manifest))
        (self.tree / "models/txn.qnt").write_text("model")
        self.file.write_text("fn prewrite() {}")
        packet = {"repo": "tikv", "base": "a" * 40, "head": "b" * 40, "changes": []}
        with patch.object(maintain, "ROOT", self.tree), patch.object(maintain, "fetch", return_value=(self.tree, "b" * 40)):
            with self.assertRaisesRegex(ValueError, "omitted or misclassified"):
                maintain.record(packet, {})
        self.assertEqual(json.loads((self.tree / "config/sources.json").read_text())["repos"]["tikv"]["commit"], "a" * 40)


if __name__ == "__main__":
    unittest.main()
