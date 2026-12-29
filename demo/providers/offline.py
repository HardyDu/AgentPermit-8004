"""Reproducible fixtures for separating proposed input from an issued authorization."""

import json
from pathlib import Path

from ..local import role


def fixture(name, vault):
    path = Path(__file__).resolve().parents[1] / "fixtures/proposals.json"
    values = json.loads(path.read_text(encoding="utf-8"))[name]
    if values["target"] != "vault":
        raise ValueError("Unknown fixture target")
    values["target"] = vault
    for key in ("owner", "recipient"):
        if key in values:
            values[key] = role(values[key])
    return values
