"""Measure mined transaction gas from identical pre-states on one disposable Cancun Anvil."""

import argparse
import json
from pathlib import Path

from .local import CHAIN_ID, GENESIS, SEED, local_chain, require, role
from .policy import Policy
from .protocol import System, build_chain
from .signer import Authorizer


def measure():
    with local_chain() as (rpc, deployment):
        system = System(rpc, deployment)
        policy = Policy.local(system)
        require(system.now() < GENESIS + 300, "Unexpected local clock")
        state = rpc("evm_snapshot")
        rows = []
        for action in ("transfer", "swap"):
            previous = None
            for depth in (1, 2, 3, 4):
                require(rpc("evm_revert", state), "Could not restore the deployment")
                state = rpc("evm_snapshot")
                before = system.balances()
                require(
                    before == dict(alice_usdc=SEED, bob_usdc=0, other_usdc=0, alice_weth=0), "State drift"
                )
                require(not system.used(role("alice"), 17), "Spent benchmark nonce")
                chain = build_chain(system, depth)
                proposal = {
                    "owner": policy.owner,
                    "target": policy.vault,
                    "action": action,
                    "amount": 40_000_000,
                }
                proposal.update(
                    {"recipient": policy.recipient} if action == "transfer" else {"min_out": 2 * 10**16}
                )
                approval = Authorizer(system, policy).issue(chain, proposal)
                receipt = system.execute(chain, approval.permit, approval.data)
                gas = int(receipt["gasUsed"], 16)
                after = system.balances()
                require(
                    receipt["status"] == "0x1" and system.used(policy.owner, 17), "Unsuccessful measurement"
                )
                require(
                    after
                    == dict(
                        alice_usdc=460_000_000,
                        other_usdc=0,
                        bob_usdc=40_000_000 if action == "transfer" else 0,
                        alice_weth=2 * 10**16 if action == "swap" else 0,
                    ),
                    "Wrong settlement",
                )
                rows.append(
                    dict(
                        action=action,
                        hops=depth,
                        gasUsed=gas,
                        delta=None if previous is None else gas - previous,
                        status=1,
                        transactionHash=receipt["transactionHash"],
                        block=int(receipt["blockNumber"], 16),
                    )
                )
                previous = gas
        return dict(
            chainId=CHAIN_ID,
            evm="cancun",
            compiler="0.8.24",
            runs=200,
            viaIR=True,
            referenceIdentity="2.0.0",
            deployment=deployment,
            nonce=17,
            input=40_000_000,
            rows=rows,
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--check", type=Path, help="Compare all eight gas and signed transaction pairs")
    args = parser.parse_args()
    result = measure()
    for row in result["rows"]:
        print(f'{row["action"]:8} {row["hops"]} hops  {row["gasUsed"]:>7} gas  delta {row["delta"]}')
    if args.check:
        saved = json.loads(args.check.read_text(encoding="utf-8"))
        keys = ("action", "hops", "gasUsed", "transactionHash", "status")
        expected = [tuple(row[k] for k in keys) for row in saved["rows"]]
        observed = [tuple(row[k] for k in keys) for row in result["rows"]]
        require(len(observed) == 8 and expected == observed, "Mined gas or signed transactions changed")
        print("All eight signed transactions and gas values match the recorded deployment.")
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
