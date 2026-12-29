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

    def test_oracle_checks_revert_arguments_even_when_the_selector_matches(self):
        edited = copy.deepcopy(self.result)
        error = edited["scenarios"][3]["steps"][3]["receipt"]["revert"]
        error["args"][1] = 0
        error["raw"] = error["raw"][:-1] + "0"
        with self.assertRaisesRegex(ValueError, "Revert data"):
            verify(edited, self.html)

    def test_oracle_checks_the_tampered_bytes_actually_changed(self):
        edited = copy.deepcopy(self.result)
        row = edited["scenarios"][2]["steps"][0]
        row["submitted_hash"] = row["permit"]["calldata_hash"]
        with self.assertRaisesRegex(ValueError, "calldata comparison"):
            verify(edited, self.html)

    def test_oracle_checks_that_retry_uses_the_original_permit(self):
        edited = copy.deepcopy(self.result)
        edited["scenarios"][2]["steps"][1]["permit"]["digest"] = "0x" + "aa" * 32
        with self.assertRaisesRegex(ValueError, "Unexpected permit"):
            verify(edited, self.html)

    def test_oracle_checks_two_distinct_approvals(self):
        edited = copy.deepcopy(self.result)
        steps = edited["scenarios"][4]["steps"]
        first = steps[3]["receipt"]["events"][0]["args"]
        second = steps[5]["receipt"]["events"][0]["args"]
        second["reviewer"] = first["reviewer"]
        with self.assertRaisesRegex(ValueError, "distinct approvals"):
            verify(edited, self.html)

    def test_oracle_checks_emitter_of_transfer_event(self):
        edited = copy.deepcopy(self.result)
        edited["scenarios"][0]["steps"][0]["receipt"]["events"][0]["address"] = edited["actors"]["bob"]
        with self.assertRaisesRegex(ValueError, "Wrong execution emitter"):
            verify(edited, self.html)

    def test_viewer_escapes_nontrusted_text(self):
        edited = copy.deepcopy(self.result)
        edited["scenarios"][0]["steps"][0]["step"] = "<script>alert(1)</script>"
        html = render(edited)
        self.assertNotIn("<script>", html)
        self.assertIn("&lt;script&gt;", html)
        verify(edited, html)
