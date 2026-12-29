import unittest
from dataclasses import replace
from unittest.mock import patch

from eth_utils import keccak

from demo.local import GENESIS, role
from demo.policy import Denied, Policy
from demo.protocol import FLOOR, HOP, PERMIT, Signed, build_chain, message, swap, transfer
from demo.providers.offline import fixture
from demo.signer import Authorizer


class LocalReads:
    gateway = "0x6666666666666666666666666666666666666666"
    vault = "0x5555555555555555555555555555555555555555"

    def __init__(self):
        self.clock = GENESIS + 1
        self.revoked = set()
        self.paused = set()
        self.versions = {}
        self.inactive = set()
        self.spent = set()

    def now(self):
        return self.clock

    def read(self, signature, output, *args):
        if signature.startswith("isCurrentController"):
            return args[0] not in self.inactive
        if signature.startswith("isCapabilityPaused"):
            return args in self.paused
        if signature.startswith("isCapabilityRevoked"):
            return args in self.revoked
        raise AssertionError(signature)

    def used(self, owner, nonce):
        return (owner, nonce) in self.spent

    def version(self, owner, agent, cap):
        return self.versions.get((owner, agent, cap), 0)

    def policy_version(self):
        return 7


class TestPolicy(unittest.TestCase):
    def setUp(self):
        self.system = LocalReads()
        self.policy = Policy.local(self.system)
        self.service = Authorizer(self.system, self.policy)
        self.chain = build_chain(self.system)
        self.proposal = fixture("approved", self.policy.vault)

    def deny(self, proposal, code):
        count, next_nonce = self.service.signatures, self.service.next_nonce
        with patch("demo.signer.test_account") as signing_key:
            with self.assertRaisesRegex(Denied, "^" + code + "$"):
                self.service.issue(self.chain, proposal)
            signing_key.assert_not_called()
        self.assertEqual((count, next_nonce), (self.service.signatures, self.service.next_nonce))

    def test_owner_intent_becomes_exact_transfer_bytes(self):
        approved = self.service.issue(self.chain, self.proposal)
        permit = approved.permit
        self.assertEqual(approved.data, transfer(role("alice"), role("bob"), 40_000_000))
        self.assertEqual(permit.fields["calldataHash"], keccak(approved.data))
        self.assertEqual(permit.fields["policyVersion"], 7)
        self.assertEqual(permit.recover(PERMIT, self.policy.gateway), role("authorizer"))
        self.assertEqual(self.service.signatures, 1)

    def test_exact_limit_and_minimum_are_inclusive(self):
        self.service.issue(self.chain, dict(self.proposal, amount=60_000_000))
        request = dict(fixture("swap", self.policy.vault), min_out=FLOOR)
        approved = self.service.issue(self.chain, request)
        self.assertEqual(approved.data, swap(role("alice"), 40_000_000, FLOOR))
        self.assertEqual(approved.permit.fields["nonce"], 18)
        self.deny(dict(request, min_out=FLOOR - 1), "INVALID_MINIMUM")

    def test_wrong_recipient_and_out_of_bounds_request(self):
        self.deny(fixture("wrong_recipient", self.policy.vault), "RECIPIENT_MISMATCH")
        self.deny(fixture("above_limit", self.policy.vault), "AMOUNT_EXCEEDS_POLICY")
        self.deny(dict(self.proposal, amount=60_000_001), "AMOUNT_EXCEEDS_POLICY")

    def test_strict_schema_rejects_missing_extra_or_ambiguous_fields(self):
        self.deny(None, "INVALID_PROPOSAL")
        self.deny({}, "UNKNOWN_ACTION")
        self.deny(dict(self.proposal, action="lend"), "UNKNOWN_ACTION")
        for field in ("owner", "amount", "recipient", "target"):
            with self.subTest(missing=field):
                self.deny(
                    {k: v for k, v in self.proposal.items() if k != field}, "UNEXPECTED_OR_MISSING_FIELDS"
                )
        for field in ("nonce", "calldata", "deadline", "signer", "max_input", "policy"):
            with self.subTest(added=field):
                self.deny(dict(self.proposal, **{field: 999}), "UNEXPECTED_OR_MISSING_FIELDS")

    def test_no_implicit_conversion_of_money(self):
        for amount in (None, True, -1, 0, 40.0, "40000000", 2**256, {}):
            with self.subTest(amount=amount):
                self.deny(dict(self.proposal, amount=amount), "INVALID_AMOUNT")

    def test_unapproved_account_target_or_capability(self):
        self.deny(dict(self.proposal, owner=role("other")), "OWNER_MISMATCH")
        self.deny(dict(self.proposal, target=role("other")), "TARGET_MISMATCH")
        self.service = Authorizer(self.system, replace(self.policy, capabilities=(0,)))
        self.deny(self.proposal, "ACTION_DISABLED")

    def test_each_hop_must_still_be_usable(self):
        for agent in (0, 1):
            self.system.inactive.add(agent)
            self.deny(self.proposal, "IDENTITY_INACTIVE")
            self.system.inactive.clear()
            self.system.paused.add((agent, 1))
            self.deny(self.proposal, "PAUSED")
            self.system.paused.clear()
            self.system.revoked.add((role("alice"), agent, 1))
            self.deny(self.proposal, "REVOKED")
            self.system.revoked.clear()
            self.system.versions[(role("alice"), agent, 1)] = 2
            self.deny(self.proposal, "STALE_GRANT")
            self.system.versions.clear()

    def test_transfer_revocation_does_not_affect_existing_swap_scope(self):
        self.system.revoked.add((role("alice"), 0, 1))
        self.system.versions[(role("alice"), 0, 1)] = 1
        self.deny(self.proposal, "REVOKED")
        self.service.issue(self.chain, fixture("swap", self.policy.vault))
        self.assertEqual(self.service.signatures, 1)

    def test_missing_live_state_never_calls_the_signer(self):
        for method in ("read", "now", "version", "policy_version", "used"):
            with self.subTest(method=method), patch.object(
                self.system, method, side_effect=OSError("RPC offline")
            ):
                self.deny(self.proposal, "NONCE_UNREADABLE" if method == "used" else "UNVERIFIABLE_AUTHORITY")

    def test_short_lifetime_clamps_the_permit_deadline(self):
        self.system.clock = GENESIS + 599
        approval = self.service.issue(self.chain, self.proposal)
        self.assertEqual(approval.permit.fields["deadline"], GENESIS + 600)
        self.system.clock = GENESIS + 601
        self.deny(self.proposal, "DELEGATION_EXPIRED")

    def test_skip_spent_number_and_reserve_unsubmitted_numbers(self):
        self.system.spent.add((role("alice"), 17))
        one = self.service.issue(self.chain, self.proposal)
        two = self.service.issue(self.chain, self.proposal)
        self.assertEqual((one.permit.fields["nonce"], two.permit.fields["nonce"]), (18, 19))

    def test_altered_or_disconnected_delegation_is_refused(self):
        self.chain[1].fields["prevHopHash"] = bytes(32)
        self.deny(self.proposal, "BROKEN_CHAIN")
        self.chain = build_chain(self.system)
        self.chain[1] = Signed(self.chain[1].fields, self.chain[0].signature)
        self.deny(self.proposal, "BAD_HOP_SIGNATURE")
        self.chain = []
        self.deny(self.proposal, "INVALID_HOP_COUNT")

    def test_even_a_signed_child_cannot_enlarge_the_parent_grant(self):
        from demo.local import test_account

        values = dict(self.chain[-1].fields, maxValuePerCall=100_000_001)
        signature = test_account("planner").sign_message(message(HOP, values, self.policy.gateway)).signature
        self.chain[-1] = Signed(values, signature)
        self.deny(self.proposal, "EXPANDED_SCOPE")

    def test_1_to_4_hops_authenticate_independently(self):
        for n in range(1, 5):
            chain = build_chain(self.system, n)
            p = self.service.issue(chain, self.proposal).permit
            self.assertEqual(
                p.fields["delegationTipHash"], message(HOP, chain[-1].fields, self.policy.gateway).body
            )
            self.assertEqual(p.fields["agentId"], 1)
