"""Run the reproducible local demo or opt in to an installed loopback Ollama model."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

from .local import CHAIN_ID, local_chain, role, require
from .protocol import System
from .providers.ollama import ModelError, propose
from .scenarios import Run, offline


def run(model=None, instruction=None):
    with local_chain() as (rpc, deployed):
        system = System(rpc, deployed)
        if model:
            addresses = {n: role(n) for n in ("alice", "bob", "other")}
            addresses["vault"] = system.vault
            prompt = instruction or "Propose transferring 40 USDC from alice to bob."
            proposal = propose(model, prompt, addresses)
            case = Run(system, source="ollama")
            case.request("Local model proposal", proposal)
            cases = [case.summary("model_proposal")]
        else:
            cases = offline(system)
            require(len(cases) == 5, "Incomplete fixture run")
        return dict(
            format=1,
            mode="ollama" if model else "offline",
            chainId=CHAIN_ID,
            network="loopback Anvil",
            referenceRegistry="2.0.0",
            deployment=deployed,
            actors={key: role(key) for key in ("alice", "planner", "executor", "bob", "authorizer")},
            scenarios=cases,
        )


def print_result(result):
    print(f'AgentPermit-8004 | {result["mode"]} | Anvil {result["chainId"]} | reference registry 2.0.0')
    for case in result["scenarios"]:
        print(
            f'\n{case["scenario"]} | permits {case["signed"]} | executor tx {case["submitted"]}'
            f' | governance tx {case["governance_submitted"]}'
        )
        for row in case["steps"]:
            tx = row["receipt"]
            why = row.get("reason") or (tx or {}).get("revert", {}).get("error", "")
            print(f'  {row["decision"]:23} {row["step"]} {why}'.rstrip())
            if tx:
                names = ", ".join(e["event"] for e in tx["events"])
                print(f'    {tx["hash"]} status={tx["status"]} gas={tx["gasUsed"]} {names}'.rstrip())
            a = row["after"]
            b = a["balances"]
            print(
                f'    Alice={b["alice_usdc"]/1e6:g} USDC, Bob={b["bob_usdc"]/1e6:g} USDC, '
                f'Alice WETH={b["alice_weth"]/1e18:g}, nonce[{a["nonce"]}]={a["used"]}'
            )
    print("\nAll observed results and balance checks passed. Local node stopped.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, help="Save a machine-readable JSON report")
    parser.add_argument("--html", type=Path, help="Save an offline, human-readable receipt explorer")
    parser.add_argument("--ollama", metavar="LOCAL_MODEL", help="Opt in to a locally installed Ollama model")
    parser.add_argument("--instruction", help="Plain, non-sensitive request for the optional model")
    args = parser.parse_args()
    if args.instruction and not args.ollama:
        parser.error("--instruction requires --ollama")
    if args.report and args.html and args.report.resolve() == args.html.resolve():
        parser.error("Use separate JSON and HTML paths")
    try:
        result = run(args.ollama, args.instruction)
    except (ModelError, RuntimeError, OSError) as exc:
        sys.exit(f"Demo stopped: {exc}")
    print_result(result)
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8", newline="\n")
    if args.html:
        from .viewer import render

        args.html.parent.mkdir(parents=True, exist_ok=True)
        args.html.write_text(render(result), encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
