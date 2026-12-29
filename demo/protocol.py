"""EIP-712 wire encoding and local chain reads shared by the demo and gas measurement."""

from __future__ import annotations

from dataclasses import dataclass
import json

from eth_abi import encode
from eth_account import Account
from eth_account.messages import encode_typed_data
from eth_utils import keccak

from .local import CHAIN_ID, GENESIS, NAMES, ROOT, Rpc, hex0, pack, require, role, test_account

SWAP, TRANSFER = 0, 1
FLOOR = 10**16
HOP, PERMIT = "DelegationHop", "ExecutionPermit"
FIXTURES = ROOT / "test/fixtures/eip712"


def sample(name):
    return json.loads((FIXTURES / (name + ".json")).read_text(encoding="utf-8"))


SCHEMAS = {HOP: sample("hop-0")["types"], PERMIT: sample("transfer")["types"]}


def fields(kind):
    return SCHEMAS[kind][kind]


def type_signature(kind):
    return kind + "(" + ",".join(item["type"] + " " + item["name"] for item in fields(kind)) + ")"


def abi_tuple(kind):
    return "(" + ",".join(x["type"] for x in fields(kind)) + ",bytes)"


EXEC_TYPES = [abi_tuple(HOP) + "[]", abi_tuple(PERMIT), "bytes"]
EXEC_SELECTOR = keccak(text="executeWithPermit(" + ",".join(EXEC_TYPES) + ")")[:4]


def message(kind, values, gateway):
    require(set(values) == {x["name"] for x in fields(kind)}, "Unexpected typed data fields")
    return encode_typed_data(
        full_message={
            "types": SCHEMAS[kind],
            "primaryType": kind,
            "message": values,
            "domain": {
                "name": "AgentPermit-8004",
                "version": "1",
                "chainId": CHAIN_ID,
                "verifyingContract": gateway,
            },
        }
    )


def vector(name):
    raw = sample(name)
    kind = raw["primaryType"]
    built = encode_typed_data(full_message=raw)
    require(raw["types"] == SCHEMAS[kind], "Conflicting schema definitions")
    return {
        "typeHash": hex0(keccak(text=type_signature(kind))),
        "domainSeparator": hex0(built.header),
        "structHash": hex0(built.body),
        "digest": hex0(keccak(b"\x19" + built.version + built.header + built.body)),
    }


@dataclass(frozen=True)
class Signed:
    fields: dict
    signature: bytes

    def abi(self, kind):
        return tuple(self.fields[f["name"]] for f in fields(kind)) + (self.signature,)

    def recover(self, kind, gateway):
        return Account.recover_message(message(kind, self.fields, gateway), signature=self.signature)


def encode_execution(chain, permit, data):
    return EXEC_SELECTOR + encode(EXEC_TYPES, [[h.abi(HOP) for h in chain], permit.abi(PERMIT), data])


def transfer(owner, recipient, amount):
    return pack("transferOut(address,address,uint256)", owner, recipient, amount)


def swap(owner, amount, minimum):
    return pack("swap(address,uint256,uint256)", owner, amount, minimum)


class System:
    def __init__(self, rpc: Rpc, deployment):
        self.rpc = rpc
        self.gateway = deployment["gateway"]
        self.registry = deployment["registry"]
        self.vault = deployment["vault"]
        self.identity = deployment["identity"]

    def now(self):
        return int(self.rpc("eth_getBlockByNumber", "latest", False)["timestamp"], 16)

    def read(self, signature, output, *args):
        return self.rpc.read(self.registry, signature, output, *args)

    def version(self, owner, agent_id, cap):
        return self.read("getCapabilityAuthVersion(address,uint256,uint8)", "uint64", owner, agent_id, cap)

    def policy_version(self):
        return self.read("getPolicyVersion(address)", "uint64", self.vault)

    def used(self, owner, nonce):
        return self.rpc.read(self.gateway, "usedNonces(address,uint256)", "bool", owner, nonce)

    def balances(self):
        return {
            key: self.rpc.read(self.vault, function + "(address)", "uint256", role(label))
            for key, function, label in (
                ("alice_usdc", "balanceOf", "alice"),
                ("bob_usdc", "balanceOf", "bob"),
                ("other_usdc", "balanceOf", "other"),
                ("alice_weth", "wethBalanceOf", "alice"),
            )
        }

    def execute(self, chain, permit, data):
        return self.rpc.send("executor", self.gateway, encode_execution(chain, permit, data))

    def govern(self, actor, function, *args):
        receipt = self.rpc.send(actor, self.registry, pack(function, *args))
        require(receipt["status"] == "0x1", "Governance transaction reverted")
        return receipt


def build_chain(system, depth=2, start=GENESIS):
    """Simulate owners of throwaway EOAs granting a specific, independently fixed scope."""
    require(1 <= depth <= 4, "Depth must be 1..4")
    names = ["planner", "strategist", "risk"][: depth - 1] + ["executor"]
    owner = role("alice")
    previous = bytes(32)
    grantor = "alice"
    result = []
    for index, grantee in enumerate(names):
        agent_id = NAMES.index(grantee)
        args = dict(
            hopIndex=index,
            delegator=role(grantor),
            delegatee=role(grantee),
            agentId=agent_id,
            allowedCapsMask=3,
            maxValuePerCall=100_000_000 if index == 0 else 60_000_000,
            allowedTarget=system.vault,
            allowedRecipient=role("bob"),
            minOutFloor=FLOOR,
            swapAuthVersion=system.version(owner, agent_id, SWAP),
            transferAuthVersion=system.version(owner, agent_id, TRANSFER),
            prevHopHash=previous,
            deadline=start + (1800 if index == 0 else 600),
        )
        typed = message(HOP, args, system.gateway)
        signature = bytes(test_account(grantor).sign_message(typed).signature)
        result.append(Signed(args, signature))
        previous, grantor = typed.body, grantee
    return result
