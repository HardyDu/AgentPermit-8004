"""Count actual model transitions across every sequence, independently of handler dispatches."""

import csv
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
COLUMNS = (
    "successes",
    "denials",
    "rollbacks",
    "replays",
    "toggles",
    "pauses",
    "failed_reviews",
    "approvals",
    "recoveries",
    "shutdowns",
)


def main():
    target = ROOT / ".local/metrics/invariants.csv"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("", encoding="ascii")
    env = {**os.environ, "FOUNDRY_PROFILE": "metrics", "AGENTPERMIT_RECORD_COUNTERS": "true"}
    result = subprocess.run(
        [
            "forge",
            "test",
            "--match-test",
            "^invariant_LedgerAndAuthorityMatchIndependentModel",
            "--threads",
            "1",
            "-vv",
        ],
        cwd=ROOT,
        env=env,
        encoding="utf-8",
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    print(result.stdout.encode("ascii", "replace").decode("ascii"))
    result.check_returncode()
    with target.open(encoding="ascii", newline="") as stream:
        rows = [list(map(int, row)) for row in csv.reader(stream)]
    # Forge 1.7.1 replays the final sequence to report its logs. Count the 128 generated runs only.
    if len(rows) == 129 and rows[-1] == rows[-2]:
        rows.pop()
    if len(rows) != 128 or any(len(row) != len(COLUMNS) for row in rows):
        raise RuntimeError(f"Expected one complete record per sequence, got {len(rows)}")
    totals = dict(zip(COLUMNS, map(sum, zip(*rows))))
    dispatch = dict(re.findall(r"GatewayHandler\s*\|\s*(\w+)\s*\|\s*(\d+)", result.stdout))
    if (
        sum(map(int, dispatch.values())) != 4096
        or int(dispatch["attempt"]) != totals["successes"] + totals["denials"]
        or int(dispatch["failAtVault"]) != totals["rollbacks"]
    ):
        raise RuntimeError("Sequence counts disagree with Forge selector metrics")
    if min(totals.values()) <= 0 or totals["replays"] != totals["successes"]:
        raise RuntimeError(f"Insufficient state coverage: {totals}")
    print(f"Aggregate across {len(rows)} sequences")
    for name, count in totals.items():
        print(f"  {name}: {count}")


if __name__ == "__main__":
    main()
