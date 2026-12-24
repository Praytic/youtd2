import copy
import hashlib
import json
import unittest

import coverage_check as checker


class CoverageTests(unittest.TestCase):
    def setUp(self):
        self.data = json.loads((checker.ROOT / "spec/coverage.json").read_text())
        self.previous = copy.deepcopy(self.data)
        self.path = "src/creeps/wave.gd"

    def test_current_and_new_paths(self):
        self.assertEqual([], list(checker.validate(self.data)))
        self.data["unmodeled"].pop()
        self.assertIn("unclassified", next(checker.validate(self.data)))

    def test_unknown_event_and_property(self):
        model = self.data["models"]["Lockstep"]
        model["events"].append("invented")
        model["properties"].append("InventedInv")
        self.assertEqual(2, len(list(checker.validate(self.data))))

    def test_only_related_evidence_counts(self):
        changed = {self.path, "spec/coverage.json", "spec/Session.tla"}
        self.assertTrue(list(checker.drift(self.data, self.previous, changed)))
        changed.add("spec/WavesTrace.tla")
        self.assertEqual([], list(checker.drift(self.data, self.previous, changed)))

    def test_rationale_bound_to_content(self):
        note = {"sha256": "old", "reason": "Renamed a local variable"}
        self.data["rationales"][self.path] = note
        self.assertTrue(list(checker.drift(self.data, self.previous, {self.path})))
        note["sha256"] = hashlib.sha256((checker.ROOT / self.path).read_bytes()).hexdigest()
        self.assertEqual([], list(checker.drift(self.data, self.previous, {self.path})))

    def test_deletion_still_needs_review(self):
        self.data["models"]["Waves"]["paths"].remove("creeps/wave")
        self.assertTrue(list(checker.drift(self.data, self.previous, {self.path})))
