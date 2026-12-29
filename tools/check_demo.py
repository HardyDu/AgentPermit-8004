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


def check_revert(error, outcome, alice, nonce):
    # Fixed ABI expectations for these five recorded cases. Do not reuse the decoder under test.
    selector, args = {
        "NonceAlreadyUsed": ("0xe90aded4", [alice, nonce]),
        "CalldataHashMismatch": ("0xcb8a4609", []),
        "CapabilityRevoked": ("0x9c3b727b", [0, 1]),
        "AuthVersionMismatch": ("0x872ae3c0", [0]),
        "CapabilityPaused": ("0x08d30bbd", [0, 1]),
    }[outcome]
    words = [int(v, 16) if isinstance(v, str) else v for v in args]
    raw = selector + "".join(f"{word:064x}" for word in words)
    check(
        error == dict(error=outcome, args=args, selector=selector, raw=raw, source="eth_call at parent block"),
        "Revert data does not match the expected error and arguments",
    )


def check_governance(case_name, row, registry, alice, index, reviewers):
    expected = {
        "selective_revocation": [
            ("alice", ["CapabilityRevoked"]),
            ("alice", ["CapabilityReauthorized"]),
        ],
        "pause_and_recovery": [
            ("guardian", ["CapabilityPaused"]),
            ("reviewerA", ["ReviewSubmitted"]),
            ("reviewerB", ["ReviewSubmitted", "CapabilityRecovered"]),
        ],
    }
    actor, names = expected[case_name][index]
    events = row["receipt"]["events"]
    check(row["actor"] == actor and [e["event"] for e in events] == names, "Governance sequence")
    for event in events:
        args = event["args"]
        check(event["address"] == registry, "Wrong governance emitter")
        check(args["agentId"] == 0 and args["capabilityId"] == 1, "Wrong governance scope")
        if actor == "alice":
            check(args["owner"] == alice and args["version"] == index + 1, "Wrong grant version")
        else:
            check(args["round"] == 1, "Wrong review round")
        if event["event"] == "ReviewSubmitted":
            check(args["passed"] is True and args["reviewer"] not in reviewers, "Expected distinct approvals")
            reviewers.add(args["reviewer"])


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
    alice = report["actors"]["alice"]
    deployment = report["deployment"]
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
        issued = {}
        reviewers = set()
        governed = 0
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
            if row["signed"]:
                check(number == 17 + len(issued) and row["signed"] == 1, "Nonce allocation")
                issued[number] = row["permit"]
            if status in ("EXECUTED", "REVERTED", "SIGNED_ONLY"):
                permit = row["permit"]
                check(issued.get(number) == permit and permit["nonce"] == number, "Unexpected permit")
                check(permit["value"] == 40_000_000, "Unexpected permit amount")
                if row["submitted"]:
                    changed = row["submitted_hash"] != permit["calldata_hash"]
                    check(changed == (outcome == "CalldataHashMismatch"), "Unexpected calldata comparison")
            if tx:
                check(re.fullmatch("0x[0-9a-f]{64}", tx["hash"]) and tx["gasUsed"] > 0, "Missing receipt")
                check(tx["status"] == int(status != "REVERTED"), "Receipt status")
                check(tx["hash"] in html, "Missing receipt in HTML")
            if status == "EXECUTED":
                check(number not in used and row["submitted"] == 1, "Repeat settlement")
                used.add(number)
                events = tx["events"]
                check(len(events) == 2 and events[1]["event"] == "PermitExecuted", "Execution events")
                check(
                    [event["address"] for event in events] == [deployment["vault"], deployment["gateway"]],
                    "Wrong execution emitter",
                )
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
                check_revert(tx["revert"], outcome, alice, number)
            elif status == "GOVERNANCE":
                check(tx and tx["events"] and row["governance_submitted"] == 1, "Missing governance log")
                check_governance(name, row, deployment["registry"], alice, governed, reviewers)
                governed += 1
            else:
                check(status == "SIGNED_ONLY" and not tx and row["signed"] == 1, "Unexpected submission")
            check(after["balances"] == prior and after["executor_tx_count"] == sent, "Incorrect settlement")
            check(after["nonce"] == number and after["used"] == (number in used), "Wrong nonce state")
        check(sent == submitted and signed == signatures and governed == governance, "Activity count mismatch")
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
