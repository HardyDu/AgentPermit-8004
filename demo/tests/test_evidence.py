import copy
import json
import unittest

from demo.protocol import ROOT
from demo.viewer import render
from tools.check_demo import verify


class TestReceiptEvidence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.result = json.loads((ROOT / "docs/evidence/M5-demo.json").read_text(encoding="utf-8"))
        cls.html = (ROOT / "docs/evidence/M5-demo.html").read_text(encoding="utf-8")

    def test_archived_report_matches_view_and_ledger(self):
        self.assertEqual(render(self.result), self.html)
        counts = verify(self.result, self.html)
        self.assertEqual(counts["EXECUTED"], 5)
        self.assertEqual(counts["REVERTED"], 6)

    def test_oracle_reports_a_corrupted_balance(self):
        edited = copy.deepcopy(self.result)
        edited["scenarios"][0]["steps"][0]["after"]["balances"]["bob_usdc"] += 1
        with self.assertRaisesRegex(ValueError, "Incorrect settlement"):
            verify(edited, self.html)

    def test_oracle_reports_a_wrong_revert_selector(self):
        edited = copy.deepcopy(self.result)
        edited["scenarios"][2]["steps"][0]["receipt"]["revert"]["selector"] = "0xffffffff"
        with self.assertRaisesRegex(ValueError, "Revert data"):
            verify(edited, self.html)

    def test_viewer_escapes_nontrusted_text(self):
        edited = copy.deepcopy(self.result)
        edited["scenarios"][0]["steps"][0]["step"] = "<script>alert(1)</script>"
        html = render(edited)
        self.assertNotIn("<script>", html)
        self.assertIn("&lt;script&gt;", html)
        verify(edited, html)
