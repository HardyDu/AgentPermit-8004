"""Decode and cross-check actual mined logs and revert data. Do not accept pre-written outcomes."""

from eth_abi import decode
from eth_utils import keccak, to_checksum_address

from .local import RpcError, hex0, require, unhex
from .protocol import TRANSFER

EVENTS = {
    "TransferExecuted(address,address,uint256)": (("user", "to"), ("amount",)),
    "SwapExecuted(address,uint256,uint256)": (("user",), ("amountIn", "amountOut")),
    "PermitExecuted(address,uint256,uint8,address,uint256,uint256)": (
        ("owner", "agentId", "capabilityId"),
        ("target", "nonce", "value"),
    ),
    "CapabilityRevoked(address,uint256,uint8,uint64)": (("owner", "agentId", "capabilityId"), ("version",)),
    "CapabilityReauthorized(address,uint256,uint8,uint64)": (
        ("owner", "agentId", "capabilityId"),
        ("version",),
    ),
    "CapabilityPaused(uint256,uint8,address,uint64,string)": (
        ("agentId", "capabilityId", "guardian"),
        ("round", "reason"),
    ),
    "ReviewSubmitted(uint256,uint8,address,bytes32,uint64,bool)": (
        ("agentId", "capabilityId", "reviewer"),
        ("receiptId", "round", "passed"),
    ),
    "CapabilityRecovered(uint256,uint8,uint64)": (("agentId", "capabilityId"), ("round",)),
}
TOPICS = {hex0(keccak(text=sig)): sig for sig in EVENTS}
ERRORS = {
    keccak(text=sig)[:4]: sig
    for sig in (
        "CalldataHashMismatch()",
        "InvalidPermitSignature()",
        "CapabilityRevoked(uint256,uint8)",
        "CapabilityPaused(uint256,uint8)",
        "AuthVersionMismatch(uint256)",
        "NonceAlreadyUsed(address,uint256)",
        "InsufficientOutput(uint256,uint256)",
        "InsufficientBalance(uint256,uint256)",
        "RecipientMismatch()",
        "HopExpired(uint256)",
        "PermitExpired()",
        "PolicyVersionMismatch()",
        "InvalidValue(uint256,uint256)",
    )
}


def normalize(item):
    if isinstance(item, bytes):
        return hex0(item)
    if isinstance(item, str) and item.startswith("0x") and len(item) == 42:
        return to_checksum_address(item)
    return item


def event(log):
    sig = TOPICS[log["topics"][0]]
    indexed, plain = EVENTS[sig]
    types = sig.split("(", 1)[1][:-1].split(",")
    require(len(log["topics"]) == len(indexed) + 1, "Event topics mismatch")
    values = [decode([t], unhex(raw))[0] for t, raw in zip(types, log["topics"][1:])]
    values.extend(decode(types[len(indexed) :], unhex(log["data"])))
    return dict(
        event=sig.split("(")[0],
        address=to_checksum_address(log["address"]),
        args=dict(zip(indexed + plain, map(normalize, values))),
    )


def reason(rpc, receipt):
    # In this harness the rejected transaction is the sole transaction in its block.
    block = rpc("eth_getBlockByNumber", receipt["blockNumber"], False)
    require(block["transactions"] == [receipt["transactionHash"]], "Cannot isolate revert pre-state")
    tx = rpc("eth_getTransactionByHash", receipt["transactionHash"])
    call = {"from": tx["from"], "to": tx["to"], "data": tx["input"], "value": tx["value"], "gas": tx["gas"]}
    try:
        rpc("eth_call", call, hex(int(receipt["blockNumber"], 16) - 1))
    except RpcError as err:
        require(isinstance(err.data, str) and err.data.startswith("0x"), "Missing revert bytes")
        data = unhex(err.data)
        require(data[:4] in ERRORS, f"Unrecognized selector {hex0(data[:4])}")
        sig = ERRORS[data[:4]]
        args = sig.split("(")[1][:-1]
        values = decode(args.split(",") if args else [], data[4:])
        return dict(
            error=sig.split("(")[0],
            selector=hex0(data[:4]),
            args=list(map(normalize, values)),
            source="eth_call at parent block",
            raw=hex0(data),
        )
    raise RuntimeError("The rejected transaction succeeded during replay")


def summarize(system, receipt):
    status = int(receipt["status"], 16)
    result = dict(
        hash=receipt["transactionHash"],
        status=status,
        gasUsed=int(receipt["gasUsed"], 16),
        block=int(receipt["blockNumber"], 16),
        events=[event(log) for log in receipt["logs"]],
    )
    if not status:
        require(not result["events"], "Reverted transaction kept events")
        result["revert"] = reason(system.rpc, receipt)
    return result


def verify_success(system, summary, approval):
    p = approval.permit.fields
    events = summary["events"]
    require(summary["status"] == 1 and len(events) == 2, "Missing success events")
    require(
        events[0]["address"] == system.vault and events[1]["address"] == system.gateway, "Wrong log emitter"
    )
    require(
        events[1]["event"] == "PermitExecuted"
        and events[1]["args"]
        == {k: p[k] for k in ("owner", "agentId", "capabilityId", "target", "nonce", "value")},
        "Permit event mismatch",
    )
    if p["capabilityId"] == TRANSFER:
        _, payee, amount = decode(["address", "address", "uint256"], approval.data[4:])
        require(
            events[0]["event"] == "TransferExecuted"
            and events[0]["args"] == dict(user=p["owner"], to=to_checksum_address(payee), amount=amount),
            "Wrong transfer log",
        )
    else:
        require(
            events[0]["event"] == "SwapExecuted"
            and events[0]["args"]
            == dict(user=p["owner"], amountIn=p["value"], amountOut=p["value"] * 500_000_000),
            "Wrong swap log",
        )
    require(system.used(p["owner"], p["nonce"]), "Successful permit not consumed")
