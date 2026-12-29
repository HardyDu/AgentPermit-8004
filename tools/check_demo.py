"""Check public evidence independently of the receipt generator. Uses the standard library only."""

import argparse
from collections import Counter
from html.parser import HTMLParser
import json
from pathlib import Path
import re


def check(condition, message):
    if not condition:
        raise ValueError(message)


class HTMLAudit(HTMLParser):
    def __init__(self):
        super().__init__()
        self.sections = 0
        self.reports = 0

    def handle_starttag(self, tag, attrs):
        check(
            tag not in {"script", "iframe", "object", "embed", "form", "link", "img"},
            "Non-local HTML feature",
        )
        for name, value in attrs:
            check(not name.startswith("on"), "Unexpected script attribute")
            if name in ("href", "src"):
                check(value.startswith("#"), "Viewer depends on an external resource")
        self.sections += tag == "section"
        self.reports += tag == "pre"


def verify(report, html):
    check(report["chainId"] == 31337 and report["mode"] == "offline", "Expected local fixture verification")
    check(report["referenceRegistry"] == "2.0.0", "Unexpected registry")
    check(report["deployment"]["deployment_transactions"] == 19, "Incomplete deployment")
    cases = {c["scenario"]: c for c in report["scenarios"]}
    expected = {
        "transfer_and_replay": (1, 2, 0, ["EXECUTED", "NonceAlreadyUsed"]),
        "policy_denials": (0, 0, 0, ["RECIPIENT_MISMATCH", "AMOUNT_EXCEEDS_POLICY"]),
        "tamper_and_retry": (1, 2, 0, ["CalldataHashMismatch", "EXECUTED"]),
        "selective_revocation": (
            3,
            4,
            2,
            [
                "SIGNED_ONLY",
                "SIGNED_ONLY",
                "GOVERNANCE",
                "CapabilityRevoked",
                "EXECUTED",
                "REVOKED",
                "GOVERNANCE",
                "AuthVersionMismatch",
                "EXECUTED",
            ],
        ),
        "pause_and_recovery": (
            1,
            3,
            3,
            [
                "SIGNED_ONLY",
                "GOVERNANCE",
                "CapabilityPaused",
                "GOVERNANCE",
                "CapabilityPaused",
                "GOVERNANCE",
                "EXECUTED",
            ],
        ),
    }
    check(len(report["scenarios"]) == len(expected) and cases.keys() == expected.keys(), "Missing scenario")
    counts = Counter()
    for name, (signatures, submitted, governance, decisions) in expected.items():
        case = cases[name]
        check(case["source"] == "fixture", "Unexpected provenance")
        check(
            (case["signed"], case["submitted"], case["governance_submitted"])
            == (signatures, submitted, governance),
            name,
        )
        check(len(case["steps"]) == len(decisions), "Unexpected step count")
        prior = dict(alice_usdc=500_000_000, bob_usdc=0, other_usdc=0, alice_weth=0)
        used = set()
        sent = 0
        signed = 0
        for row, outcome in zip(case["steps"], decisions):
            tx = row["receipt"]
            status = row["decision"]
            counts[status] += 1
            before, after = row["before"], row["after"]
            number = before["nonce"]
            check(before["balances"] == prior and before["executor_tx_count"] == sent, "Discontinuous state")
            check(before["used"] == (number in used), "Wrong pre-execution nonce")
            sent += row["submitted"]
            signed += row["signed"]
            reason = row.get("reason") or (tx or {}).get("revert", {}).get("error", status)
            check(reason == outcome, f"Unexpected decision {name}: {reason}")
            if tx:
                check(re.fullmatch("0x[0-9a-f]{64}", tx["hash"]) and tx["gasUsed"] > 0, "Missing receipt")
                check(tx["status"] == int(status != "REVERTED"), "Receipt status")
                check(tx["hash"] in html, "Missing receipt in HTML")
            if status == "EXECUTED":
                check(number not in used and row["submitted"] == 1, "Repeat settlement")
                used.add(number)
                events = tx["events"]
                check(len(events) == 2 and events[1]["event"] == "PermitExecuted", "Execution events")
                check(events[1]["args"]["nonce"] == number, "Emitted nonce")
                check(events[1]["args"]["owner"] == report["actors"]["alice"], "Wrong funds owner")
                check(events[1]["args"]["value"] == 40_000_000, "Unexpected payment")
                prior["alice_usdc"] -= 40_000_000
                if events[0]["event"] == "TransferExecuted":
                    check(events[0]["args"]["to"] == report["actors"]["bob"], "Wrong payment destination")
                    prior["bob_usdc"] += 40_000_000
                else:
                    check(events[0]["event"] == "SwapExecuted", "Wrong operation")
                    prior["alice_weth"] += 2 * 10**16
            elif status == "DENIED_BEFORE_SIGNATURE":
                check(not tx and not row["signed"] and not row["submitted"], "Denied request had effects")
            elif status == "REVERTED":
                check(not tx["events"] and row["submitted"] == 1, "Revert evidence")
                check(tx["revert"]["raw"].startswith(tx["revert"]["selector"]), "Revert data")
            elif status == "GOVERNANCE":
                check(tx and tx["events"] and row["governance_submitted"] == 1, "Missing governance log")
            else:
                check(status == "SIGNED_ONLY" and not tx and row["signed"] == 1, "Unexpected submission")
            check(after["balances"] == prior and after["executor_tx_count"] == sent, "Incorrect settlement")
            check(after["nonce"] == number and after["used"] == (number in used), "Wrong nonce state")
        check(sent == submitted and signed == signatures, "Activity count mismatch")
    check(
        counts == Counter(EXECUTED=5, REVERTED=6, DENIED_BEFORE_SIGNATURE=3, SIGNED_ONLY=3, GOVERNANCE=5),
        "Outcome coverage",
    )
    audit = HTMLAudit()
    audit.feed(html)
    check(audit.sections == 5 and audit.reports == sum(counts.values()), "Incomplete HTML")
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("html", type=Path)
    args = parser.parse_args()
    result = verify(
        json.loads(args.report.read_text(encoding="utf-8")), args.html.read_text(encoding="utf-8")
    )
    print("Verified all 5 independent scenarios, 22 steps and 16 mined receipts.", dict(result))


if __name__ == "__main__":
    main()
