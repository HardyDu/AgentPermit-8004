"""One-process local signing service. The model never receives a signing capability."""

from __future__ import annotations

from dataclasses import dataclass

from eth_utils import keccak

from .local import test_account
from .policy import Denied, authorize
from .protocol import PERMIT, Signed, message


@dataclass(frozen=True)
class Approval:
    permit: Signed
    data: bytes


class Authorizer:
    def __init__(self, system, policy, first_nonce=17):
        self.system = system
        self.policy = policy
        self.next_nonce = first_nonce
        self.signatures = 0

    def issue(self, chain, request):
        prepared = authorize(self.system, self.policy, chain, request)
        p = self.policy
        try:
            while self.system.used(p.owner, self.next_nonce):
                self.next_nonce += 1
        except Exception as exc:
            raise Denied("NONCE_UNREADABLE") from exc
        values = dict(
            delegationTipHash=prepared.tip,
            owner=p.owner,
            executor=p.executor,
            agentId=prepared.executor_id,
            capabilityId=prepared.cap,
            target=p.vault,
            calldataHash=keccak(prepared.data),
            value=prepared.amount,
            authVersion=prepared.auth_version,
            policyVersion=prepared.policy_version,
            nonce=self.next_nonce,
            deadline=prepared.deadline,
        )
        typed = message(PERMIT, values, p.gateway)
        signature = bytes(test_account("authorizer").sign_message(typed).signature)
        self.signatures += 1
        self.next_nonce += 1
        return Approval(Signed(values, signature), prepared.data)
