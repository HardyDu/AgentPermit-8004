"""Launch a private loopback Anvil, deploy the checked-in contracts and verify the wiring."""

from __future__ import annotations

import contextlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import time
import urllib.error
import urllib.request

from eth_abi import decode, encode
from eth_account import Account
from eth_utils import keccak, to_checksum_address

ROOT = Path(__file__).resolve().parents[1]
CHAIN_ID = 31337
GENESIS = 2_000_000_000
NAMES = ("planner", "executor", "strategist", "risk")
ROLE_NAMES = (*NAMES, "alice", "bob", "guardian", "reviewerA", "reviewerB", "authorizer", "other")
SEED = 500_000_000


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def test_account(label: str):
    """Public labels, for local tests only. Never fund these addresses outside this process."""
    require(label in ROLE_NAMES, "Unknown local role")
    return Account.from_key(keccak(text="AgentPermit/local/v1/" + label))


def role(label: str) -> str:
    return test_account(label).address


def unhex(value: str) -> bytes:
    return bytes.fromhex(value.removeprefix("0x"))


def hex0(value: bytes) -> str:
    return "0x" + value.hex()


def pack(signature: str, *values) -> bytes:
    """Encode a flat Solidity ABI call. The gateway's nested tuples use their own encoder."""
    names = signature.split("(", 1)[1][:-1]
    return keccak(text=signature)[:4] + encode(names.split(",") if names else [], values)


class RpcError(RuntimeError):
    def __init__(self, error):
        self.data = error.get("data")
        super().__init__(str(error.get("message", "RPC error"))[:240])


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Rpc:
    def __init__(self, port: int):
        require(type(port) is int and 1 <= port <= 65535, "Invalid local port")
        self.url = f"http://127.0.0.1:{port}"
        self.http = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

    def __call__(self, method, *params):
        body = json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params)).encode()
        req = urllib.request.Request(self.url, body, headers={"Content-Type": "application/json"})
        with self.http.open(req, timeout=15) as reply:
            answer = json.load(reply)
        if "error" in answer:
            raise RpcError(answer["error"])
        return answer["result"]

    def read(self, address, signature, result, *args):
        data = self("eth_call", {"to": address, "data": hex0(pack(signature, *args))}, "latest")
        value = decode([result], unhex(data))[0]
        return to_checksum_address(value) if result == "address" else value

    def receipt(self, tx_hash):
        for _ in range(150):
            receipt = self("eth_getTransactionReceipt", tx_hash)
            if receipt:
                return receipt
            time.sleep(0.04)
        raise TimeoutError("Missing local transaction receipt")

    def send(self, sender, target, data):
        require(self("eth_chainId") == hex(CHAIN_ID), "Unexpected chain ID")
        account = test_account(sender)
        tx = dict(
            chainId=CHAIN_ID,
            nonce=int(self("eth_getTransactionCount", account.address, "pending"), 16),
            to=to_checksum_address(target),
            gas=2_000_000,
            gasPrice=3_000_000_000,
            value=0,
            data=data,
        )
        signed = account.sign_transaction(tx)
        tx_hash = self("eth_sendRawTransaction", hex0(signed.raw_transaction))
        require(tx_hash.lower() == hex0(signed.hash).lower(), "Unexpected transaction hash")
        return self.receipt(tx_hash)


def tool(name):
    local = ROOT / ".local/bin" / (name + (".exe" if os.name == "nt" else ""))
    binary = str(local) if local.is_file() else shutil.which(name)
    if not binary:
        raise RuntimeError(f"Missing {name}. Follow the README bootstrap instructions.")
    return binary


def environment():
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith(
            ("ETH_", "FOUNDRY_", "DAPP_", "ANVIL_", "AGENTPERMIT_", "OPENAI_", "GITHUB_", "GH_")
        )
    }
    env.update(NO_COLOR="1", NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost")
    if os.name == "nt" or (ROOT / ".local/bin/solc").is_file():
        env.update(FOUNDRY_SOLC=tool("solc"))
    elif "FOUNDRY_SOLC" in os.environ:
        env.update(FOUNDRY_SOLC=os.environ["FOUNDRY_SOLC"])
    env.update(FOUNDRY_OFFLINE="true")
    return env


def deploy(rpc: Rpc):
    """The deployer is Anvil's own unlocked account. Role keys never go to Forge or command arguments."""
    require(
        rpc("eth_chainId") == hex(CHAIN_ID) and "anvil" in rpc("web3_clientVersion").lower(),
        "Expected the newly started Anvil",
    )
    require(rpc("eth_blockNumber") == "0x0", "The demo requires an empty chain")
    deployer = rpc("eth_accounts")[0]
    rpc("anvil_setBlockTimestampInterval", 1)
    cmd = [
        tool("forge"),
        "script",
        "script/DeployLocal.s.sol:DeployLocal",
        "--offline",
        "--rpc-url",
        rpc.url,
        "--sender",
        deployer,
        "--unlocked",
        # Some local runs stall waiting for receipts after a batch of unlocked sends.
        # Confirm each setup transaction before submitting the next dependent call.
        "--slow",
        "--no-proxy",
        "--timeout",
        "30",
        "--broadcast",
        "--non-interactive",
    ]
    try:
        proc = subprocess.run(
            cmd,
            cwd=ROOT,
            env=environment(),
            text=True,
            encoding="utf-8",
            errors="replace",
            capture_output=True,
            timeout=220,
        )
    except subprocess.TimeoutExpired:
        raise RuntimeError("Local deployment timed out waiting for Forge. The temporary chain will stop.") from None
    if proc.returncode:
        detail = re.sub(r"0x[0-9a-fA-F]{64,}", "<hex>", proc.stdout + proc.stderr)
        raise RuntimeError("Local deployment failed. " + detail[-1400:])
    log = ROOT / "broadcast/DeployLocal.s.sol/31337/run-latest.json"
    broadcast = json.loads(log.read_text(encoding="utf-8"))
    txs = broadcast["transactions"]
    hashes = {tx["hash"] for tx in txs}
    require(
        len(txs) == len(hashes) == 19
        and None not in hashes
        and not broadcast["pending"]
        and len(broadcast["receipts"]) == len(txs)
        and {r["transactionHash"] for r in broadcast["receipts"]} == hashes,
        "Expected 19 distinct, confirmed deployment transactions",
    )
    creates = {
        tx["contractName"]: to_checksum_address(tx["contractAddress"])
        for tx in txs
        if tx["transactionType"] == "CREATE" and tx.get("contractName")
    }
    for tx in txs:
        require(rpc.receipt(tx["hash"])["status"] == "0x1", "A deployment transaction reverted")
    gateway = creates["ExecutionPermitGateway"]
    registry = creates["AgentDelegationRegistry"]
    vault = creates["MockDeFiVault"]
    identity = rpc.read(registry, "identityRegistry()", "address")
    require(rpc.read(identity, "getVersion()", "string") == "2.0.0", "Reference identity version")
    require(rpc.read(gateway, "registry()", "address") == registry, "Registry mismatch")
    require(rpc.read(gateway, "vault()", "address") == vault, "Gateway binding")
    require(rpc.read(vault, "gateway()", "address") == gateway, "Vault binding")
    require(rpc.read(gateway, "gatewaySigner()", "address") == role("authorizer"), "Signer mismatch")
    require(rpc.read(vault, "balanceOf(address)", "uint256", role("alice")) == SEED, "Wrong seed")
    for i, name in enumerate(NAMES):
        require(rpc.read(identity, "ownerOf(uint256)", "address", i) == role(name), "Identity mismatch")
    for name in ("alice", "executor", "guardian", "reviewerA", "reviewerB"):
        rpc("anvil_setBalance", role(name), hex(10**20))
    # Isolate signature bytes and calldata gas from the number of deployment blocks mined.
    rpc("evm_setNextBlockTimestamp", GENESIS + 60)
    rpc("evm_mine")
    require(
        int(rpc("eth_getBlockByNumber", "latest", False)["timestamp"], 16) == GENESIS + 60,
        "Unexpected local timestamp",
    )
    return {
        "gateway": gateway,
        "registry": registry,
        "vault": vault,
        "identity": identity,
        "deployment_transactions": len(txs),
    }


@contextlib.contextmanager
def local_chain():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    rpc = Rpc(port)
    cmd = [
        tool("anvil"),
        "--host",
        "127.0.0.1",
        "--port",
        str(port),
        "--chain-id",
        str(CHAIN_ID),
        "--accounts",
        "1",
        "--hardfork",
        "cancun",
        "--timestamp",
        str(GENESIS),
        "--silent",
    ]
    proc = subprocess.Popen(
        cmd,
        cwd=ROOT,
        env=environment(),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    try:
        for _ in range(150):
            if proc.poll() is not None:
                raise RuntimeError("The temporary Anvil instance failed to start")
            try:
                rpc("eth_chainId")
                break
            except OSError:
                time.sleep(0.05)
        else:
            raise TimeoutError("Local Anvil did not start")
        yield rpc, deploy(rpc)
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
