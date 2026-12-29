"""Fail-closed authorization. Proposals carry business fields only, never calldata or authority."""

from __future__ import annotations

from dataclasses import dataclass

from .local import role
from .protocol import FLOOR, HOP, SWAP, TRANSFER, message, swap, transfer

UINT256_MAX = 2**256 - 1


class Denied(Exception):
    """Public rejection code, never a copy of an untrusted proposal or RPC payload."""


def check(condition, code):
    if not condition:
        raise Denied(code)


@dataclass(frozen=True)
class Policy:
    owner: str
    vault: str
    gateway: str
    executor: str
    recipient: str
    max_input: int = 60_000_000
    min_output: int = FLOOR
    ttl: int = 300
    capabilities: tuple = (TRANSFER, SWAP)

    @classmethod
    def local(cls, system):
        # Represents an owner-confirmed configuration, outside the proposal and model's control.
        return cls(role("alice"), system.vault, system.gateway, role("executor"), role("bob"))


@dataclass(frozen=True)
class Prepared:
    tip: bytes
    executor_id: int
    cap: int
    amount: int
    data: bytes
    auth_version: int
    policy_version: int
    deadline: int


def validate_request(request, policy):
    check(type(request) is dict, "INVALID_PROPOSAL")
    action = request.get("action")
    check(action in ("transfer", "swap"), "UNKNOWN_ACTION")
    cap = TRANSFER if action == "transfer" else SWAP
    check(cap in policy.capabilities, "ACTION_DISABLED")
    expected = {"action", "owner", "target", "amount", "recipient" if cap == TRANSFER else "min_out"}
    check(set(request) == expected, "UNEXPECTED_OR_MISSING_FIELDS")
    check(request["owner"] == policy.owner, "OWNER_MISMATCH")
    check(request["target"] == policy.vault, "TARGET_MISMATCH")
    amount = request["amount"]
    check(type(amount) is int and 0 < amount <= UINT256_MAX, "INVALID_AMOUNT")
    check(amount <= policy.max_input, "AMOUNT_EXCEEDS_POLICY")
    if cap == TRANSFER:
        check(request["recipient"] == policy.recipient, "RECIPIENT_MISMATCH")
        data = transfer(policy.owner, policy.recipient, amount)
    else:
        minimum = request["min_out"]
        check(type(minimum) is int and policy.min_output <= minimum <= UINT256_MAX, "INVALID_MINIMUM")
        data = swap(policy.owner, amount, minimum)
    return cap, amount, data


def _inspect_chain(system, policy, chain, cap, amount, data):
    check(system.gateway == policy.gateway and system.vault == policy.vault, "DEPLOYMENT_MISMATCH")
    check(1 <= len(chain) <= 4, "INVALID_HOP_COUNT")
    now = system.now()
    parent = None
    previous = bytes(32)
    expected = policy.owner
    seen = set()
    for i, signed in enumerate(chain):
        hop = signed.fields
        agent = hop["agentId"]
        check(hop["hopIndex"] == i and hop["prevHopHash"] == previous, "BROKEN_CHAIN")
        check(agent not in seen, "DUPLICATE_AGENT")
        seen.add(agent)
        check(hop["delegator"] == expected, "WRONG_DELEGATOR")
        check(signed.recover(HOP, policy.gateway) == expected, "BAD_HOP_SIGNATURE")
        check(hop["allowedTarget"] == policy.vault, "DELEGATION_TARGET")
        mask = hop["allowedCapsMask"]
        check(mask in (1, 2, 3) and mask & (1 << cap), "MISSING_CAPABILITY")
        check(0 < amount <= hop["maxValuePerCall"], "DELEGATION_LIMIT")
        check(hop["deadline"] >= now, "DELEGATION_EXPIRED")
        if parent:
            check(
                mask & ~parent["allowedCapsMask"] == 0
                and hop["maxValuePerCall"] <= parent["maxValuePerCall"]
                and hop["deadline"] <= parent["deadline"]
                and hop["allowedRecipient"] == parent["allowedRecipient"]
                and hop["minOutFloor"] == parent["minOutFloor"],
                "EXPANDED_SCOPE",
            )
        if cap == TRANSFER:
            check(hop["allowedRecipient"] == policy.recipient, "DELEGATION_RECIPIENT")
        else:
            check(int.from_bytes(data[-32:], "big") >= hop["minOutFloor"], "DELEGATION_MINIMUM")
        expected = hop["delegatee"]
        check(
            system.read("isCurrentController(uint256,address)", "bool", agent, expected), "IDENTITY_INACTIVE"
        )
        check(not system.read("isCapabilityPaused(uint256,uint8)", "bool", agent, cap), "PAUSED")
        check(
            not system.read("isCapabilityRevoked(address,uint256,uint8)", "bool", policy.owner, agent, cap),
            "REVOKED",
        )
        version = system.version(policy.owner, agent, cap)
        check(hop["transferAuthVersion" if cap == TRANSFER else "swapAuthVersion"] == version, "STALE_GRANT")
        previous = message(HOP, hop, policy.gateway).body
        parent = hop
    check(expected == policy.executor, "WRONG_EXECUTOR")
    return Prepared(
        previous,
        agent,
        cap,
        amount,
        data,
        version,
        system.policy_version(),
        min(now + policy.ttl, parent["deadline"]),
    )


def authorize(system, policy, chain, request):
    cap, amount, data = validate_request(request, policy)
    try:
        return _inspect_chain(system, policy, chain, cap, amount, data)
    except Denied:
        raise
    except Exception as exc:
        # Unreadable RPC, malformed signed data and invalid signatures must all stop issuance.
        raise Denied("UNVERIFIABLE_AUTHORITY") from exc
