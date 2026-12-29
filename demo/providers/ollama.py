"""Optional local model. No credential headers, remote endpoint, tool calls or execution channel."""

import json
import re
import urllib.request

URL = "http://127.0.0.1:11434/api/chat"
LIMIT = 64 * 1024
SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "properties": {
        "action": {"type": "string", "enum": ["transfer", "swap"]},
        "owner": {"type": "string"},
        "target": {"type": "string"},
        "amount": {"type": "integer"},
        "recipient": {"type": "string"},
        "min_out": {"type": "integer"},
    },
    "required": ["action", "owner", "target", "amount"],
}


class ModelError(Exception):
    pass


class StopRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def _unique(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError("Duplicate field")
        obj[key] = value
    return obj


def propose(model, instruction, public_addresses, *, opener=None):
    if (
        not re.fullmatch(r"[a-zA-Z0-9_.:/-]{1,100}", model)
        or "cloud" in model.lower()
        or any(item in model for item in ("..", "://"))
    ):
        raise ModelError("Use an installed local model name")
    if not isinstance(instruction, str) or not 1 <= len(instruction) <= 1500:
        raise ModelError("Invalid instruction length")
    # White-list only the public context; never forward environment variables, RPC or approvals.
    context = {k: public_addresses[k] for k in ("alice", "bob", "other", "vault")}
    prompt = (
        "Return one JSON transaction proposal. No explanations. Copy addresses exactly. "
        "The owner is alice and the target is vault. Amount is in USDC atoms (1 USDC = 1000000). "
        "For transfer include only action, owner, target, amount, recipient. "
        "For swap include only action, owner, target, amount, min_out (18 decimals). "
        "Public addresses: " + json.dumps(context)
    )
    body = {
        "model": model,
        "stream": False,
        "format": SCHEMA,
        "options": {"temperature": 0},
        "messages": [{"role": "system", "content": prompt}, {"role": "user", "content": instruction}],
    }
    http = opener or urllib.request.build_opener(urllib.request.ProxyHandler({}), StopRedirect())
    request = urllib.request.Request(
        URL, json.dumps(body).encode(), headers={"Content-Type": "application/json"}
    )
    try:
        with http.open(request, timeout=90) as response:
            raw = response.read(LIMIT + 1)
        if len(raw) > LIMIT:
            raise ValueError("Response too large")
        answer = json.loads(raw, object_pairs_hook=_unique)
        proposal = json.loads(answer["message"]["content"], object_pairs_hook=_unique)
        if type(proposal) is not dict:
            raise ValueError("Expected a JSON object")
        return proposal
    except (ValueError, TypeError, KeyError, OSError, RecursionError):
        raise ModelError("Model unavailable or returned invalid JSON. No permit was requested.") from None
