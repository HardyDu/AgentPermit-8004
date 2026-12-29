"""Evidence-producing scenarios on isolated snapshots of one real local deployment."""

from __future__ import annotations

from dataclasses import dataclass
from eth_utils import keccak

from .local import SEED, hex0, require, role
from .policy import Denied, Policy
from .protocol import PERMIT, System, TRANSFER, build_chain, message, transfer
from .providers.offline import fixture
from .receipts import summarize, verify_success
from .signer import Authorizer


def redact(proposal):
    if not isinstance(proposal, dict):
        return {"valid_object": False}
    clean = {}
    for key in ("action", "amount", "min_out", "owner", "recipient", "target"):
        if key not in proposal:
            continue
        value = proposal[key]
        if key == "action":
            clean[key] = value if value in ("transfer", "swap") else "unrecognized"
        elif key in ("amount", "min_out"):
            clean[key] = str(value) if type(value) is int and 0 <= value < 2**256 else "invalid"
        else:
            clean[key] = next((n for n in ("alice", "bob", "other") if value == role(n)), "redacted")
    return clean


@dataclass
class Run:
    system: System
    source: str = "fixture"

    def __post_init__(self):
        self.policy = Policy.local(self.system)
        self.signer = Authorizer(self.system, self.policy)
        self.chain = build_chain(self.system)
        self.rows = []

    def _count(self):
        return int(self.system.rpc("eth_getTransactionCount", self.policy.executor, "latest"), 16)

    def _snapshot(self, number):
        return dict(
            balances=self.system.balances(),
            nonce=number,
            used=self.system.used(self.policy.owner, number),
            executor_tx_count=self._count(),
        )

    def request(self, label, proposal, *, send=True, mutate=False):
        issued = self.signer.signatures
        number = self.signer.next_nonce
        before = self._snapshot(number)
        try:
            approval = self.signer.issue(self.chain, proposal)
        except Denied as exc:
            after = self._snapshot(number)
            require(before == after and self.signer.signatures == issued, "Denial produced effects")
            self.rows.append(
                dict(
                    step=label,
                    source=self.source,
                    proposal=redact(proposal),
                    decision="DENIED_BEFORE_SIGNATURE",
                    reason=str(exc),
                    signed=0,
                    submitted=0,
                    before=before,
                    after=after,
                    receipt=None,
                )
            )
            return None
        require(self.signer.signatures == issued + 1, "Expected exactly one signature")
        if send:
            self.submit(label, approval, proposal=proposal, signed=1, mutate=mutate)
        else:
            after = self._snapshot(number)
            require(before == after, "Signing changed the chain")
            self.rows.append(
                dict(
                    step=label,
                    source=self.source,
                    decision="SIGNED_ONLY",
                    proposal=redact(proposal),
                    signed=1,
                    submitted=0,
                    before=before,
                    after=after,
                    receipt=None,
                    permit=self._permit(approval),
                )
            )
        return approval

    def _permit(self, approval):
        p = approval.permit
        typed = message(PERMIT, p.fields, self.system.gateway)
        require(p.recover(PERMIT, self.system.gateway) == role("authorizer"), "Wrong signer")
        return dict(
            nonce=p.fields["nonce"],
            deadline=p.fields["deadline"],
            value=p.fields["value"],
            capability=p.fields["capabilityId"],
            tip=hex0(p.fields["delegationTipHash"]),
            calldata_hash=hex0(p.fields["calldataHash"]),
            digest=hex0(keccak(b"\x19" + typed.version + typed.header + typed.body)),
        )

    def submit(self, label, approval, *, proposal=None, signed=0, mutate=False):
        p = approval.permit.fields
        data = transfer(self.policy.owner, role("other"), p["value"]) if mutate else approval.data
        before = self._snapshot(p["nonce"])
        receipt = summarize(self.system, self.system.execute(self.chain, approval.permit, data))
        after = self._snapshot(p["nonce"])
        require(after["executor_tx_count"] == before["executor_tx_count"] + 1, "Transaction count mismatch")
        if receipt["status"]:
            verify_success(self.system, receipt, approval)
            expected = dict(before["balances"])
            expected["alice_usdc"] -= p["value"]
            if p["capabilityId"] == TRANSFER:
                expected["bob_usdc"] += p["value"]
            else:
                expected["alice_weth"] += p["value"] * 500_000_000
            require(
                after["balances"] == expected and not before["used"] and after["used"],
                "Wrong settlement or nonce transition",
            )
        else:
            require(
                after["balances"] == before["balances"] and before["used"] == after["used"], "Rollback failed"
            )
        self.rows.append(
            dict(
                step=label,
                source=self.source,
                proposal=redact(proposal) if proposal else None,
                signed=signed,
                submitted=1,
                decision="EXECUTED" if receipt["status"] else "REVERTED",
                before=before,
                after=after,
                receipt=receipt,
                permit=self._permit(approval),
                submitted_hash=hex0(keccak(data)),
            )
        )

    def governance(self, label, actor, function, *args):
        before = self._snapshot(self.signer.next_nonce)
        receipt = summarize(self.system, self.system.govern(actor, function, *args))
        after = self._snapshot(self.signer.next_nonce)
        require(before == after, "Governance moved assets or consumed a permit")
        require(
            receipt["events"] and all(e["address"] == self.system.registry for e in receipt["events"]),
            "Invalid governance receipt",
        )
        self.rows.append(
            dict(
                step=label,
                source=self.source,
                decision="GOVERNANCE",
                actor=actor,
                signed=0,
                submitted=0,
                governance_submitted=1,
                before=before,
                after=after,
                receipt=receipt,
            )
        )

    def expect(self, decision, code=None, args=None):
        row = self.rows[-1]
        require(row["decision"] == decision, f"Unexpected result for {row['step']}")
        if code and decision == "REVERTED":
            require(row["receipt"]["revert"]["error"] == code, "Wrong on-chain error")
            if args is not None:
                require(row["receipt"]["revert"]["args"] == args, "Wrong on-chain error arguments")
        elif code:
            require(row["reason"] == code, "Wrong policy rejection")

    def summary(self, name):
        signed = sum(r["signed"] for r in self.rows)
        submitted = sum(r["submitted"] for r in self.rows)
        require(signed == self.signer.signatures and submitted == self._count(), "Reported activity mismatch")
        return dict(
            scenario=name,
            source=self.source,
            signed=signed,
            submitted=submitted,
            governance_submitted=sum(r.get("governance_submitted", 0) for r in self.rows),
            steps=self.rows,
        )


def offline(system):
    """Each scenario starts from exactly the same deployed state, including account nonces."""
    baseline = system.rpc("evm_snapshot")
    results = []

    def fresh():
        nonlocal baseline
        require(system.rpc("evm_revert", baseline), "Snapshot restore failed")
        baseline = system.rpc("evm_snapshot")
        require(
            system.balances() == dict(alice_usdc=SEED, bob_usdc=0, other_usdc=0, alice_weth=0), "Dirty ledger"
        )
        return Run(system)

    def proposal(key="approved"):
        return fixture(key, system.vault)

    case = fresh()
    issued = case.request("Pay Bob 40", proposal())
    case.expect("EXECUTED")
    case.submit("Reuse the consumed permit", issued)
    case.expect("REVERTED", "NonceAlreadyUsed", [role("alice"), 17])
    results.append(case.summary("transfer_and_replay"))

    case = fresh()
    case.request("Propose an unapproved recipient", proposal("wrong_recipient"))
    case.expect("DENIED_BEFORE_SIGNATURE", "RECIPIENT_MISMATCH")
    case.request("Propose 80 with a ceiling of 60", proposal("above_limit"))
    case.expect("DENIED_BEFORE_SIGNATURE", "AMOUNT_EXCEEDS_POLICY")
    results.append(case.summary("policy_denials"))

    case = fresh()
    issued = case.request("Replace Bob after signing", proposal(), mutate=True)
    case.expect("REVERTED", "CalldataHashMismatch", [])
    require(case.rows[-1]["submitted_hash"] != case.rows[-1]["permit"]["calldata_hash"], "No mutation")
    case.submit("Retry the original signed bytes", issued)
    case.expect("EXECUTED")
    results.append(case.summary("tamper_and_retry"))

    case = fresh()
    payout = case.request("Approve a transfer", proposal(), send=False)
    exchange = case.request("Approve an independent swap", proposal("swap"), send=False)
    case.governance(
        "Alice revokes Planner transfers", "alice", "revokeCapability(uint256,uint8)", 0, TRANSFER
    )
    case.submit("Submit the earlier transfer", payout)
    case.expect("REVERTED", "CapabilityRevoked", [0, TRANSFER])
    case.submit("Submit the earlier swap", exchange)
    case.expect("EXECUTED")
    case.request("Request a fresh transfer during revocation", proposal())
    case.expect("DENIED_BEFORE_SIGNATURE", "REVOKED")
    case.governance(
        "Alice reauthorizes transfers", "alice", "reauthorizeCapability(uint256,uint8)", 0, TRANSFER
    )
    case.submit("Try the stale delegation", payout)
    case.expect("REVERTED", "AuthVersionMismatch", [0])
    case.chain = build_chain(system)
    case.request("Use newly signed delegations", proposal())
    case.expect("EXECUTED")
    results.append(case.summary("selective_revocation"))

    case = fresh()
    held = case.request("Sign before a pause", proposal(), send=False)
    case.governance(
        "Pause Planner transfers",
        "guardian",
        "pauseCapability(uint256,uint8,string)",
        0,
        TRANSFER,
        "Check proposal",
    )
    case.submit("Attempt while paused", held)
    case.expect("REVERTED", "CapabilityPaused", [0, TRANSFER])
    review = "submitReviewReceipt(bytes32,uint256,uint8,uint64,bool)"
    case.governance("First approval", "reviewerA", review, keccak(text="review-A"), 0, TRANSFER, 1, True)
    case.submit("One vote is insufficient", held)
    case.expect("REVERTED", "CapabilityPaused", [0, TRANSFER])
    case.governance(
        "Second distinct approval", "reviewerB", review, keccak(text="review-B"), 0, TRANSFER, 1, True
    )
    require(case.rows[-1]["receipt"]["events"][-1]["event"] == "CapabilityRecovered", "Missing recovery")
    case.submit("Execute after recovery", held)
    case.expect("EXECUTED")
    results.append(case.summary("pause_and_recovery"))
    return results
