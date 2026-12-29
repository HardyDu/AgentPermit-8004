"""Rebuild the ERC-8004 integration fixture with native solc, outside the main dependency tree."""

import argparse
import base64
import hashlib
import io
import json
import posixpath
import re
import subprocess
import tarfile
from pathlib import Path
from urllib.request import urlopen


ROOT = Path(__file__).resolve().parents[2]
CACHE = ROOT / ".local" / "interop"
FIXTURE = ROOT / "test" / "fixtures" / "identity" / "creation.json"
REV = "b9e466c250744a7e06b13dff9d3c2844ed64f825"
UPSTREAM = f"https://raw.githubusercontent.com/erc-8004/erc-8004-contracts/{REV}/contracts"
SOURCE_SHA256 = {
    "ERC1967Proxy": "d70ae5779f17b5a0b42eea535227f4004072ccc35b4d0b4ffe7c0ed5502a25c5",
    "HardhatMinimalUUPS": "9d3b152b88733e61f40ae2de775f7448001b73d9165f23ee8bbe5dd88cd042aa",
    "IdentityRegistryUpgradeable": "18c8ca8c88493b46e54d000c96eaf7470d1f9dbfe55493fd7fa923bae543ff75",
}
# SHA-512 integrity values from this revision's package-lock.json.
OZ_SHA512 = {
    "contracts": "eCYgWnLg6WO+X52I16TZt8uEjbtdkgLC0SUX/xnAksjjrQI4Xfn4iBRoI5j55dmlOhDv1Y7BoR3cU7e3WWhC6A==",
    "contracts-upgradeable": "STJKyDzUcYuB35Zub1JpWW58JxvrFFVgQ+Ykdr8A9PGXgtq/obF5uoh07k2XmFyPxfnZdPdBdhkJ/n2YxJ87HQ==",
}


def verified_input(url, expected_digest):
    path = CACHE / url.rsplit("/", 1)[-1]
    if path.exists():
        data = path.read_bytes()
    else:
        with urlopen(url, timeout=60) as response:
            data = response.read()
    digest = hashlib.sha256 if len(expected_digest) == 32 else hashlib.sha512
    if digest(data).digest() != expected_digest:
        raise ValueError(f"Input checksum mismatch: {path.name}")
    if not path.exists():
        path.write_bytes(data)
    return data


def sources():
    CACHE.mkdir(parents=True, exist_ok=True)
    files = {}
    for name, digest in SOURCE_SHA256.items():
        data = verified_input(f"{UPSTREAM}/{name}.sol", bytes.fromhex(digest))
        files[f"contracts/{name}.sol"] = data.decode()
    roots = list(files)
    for package, digest in OZ_SHA512.items():
        url = f"https://registry.npmjs.org/@openzeppelin/{package}/-/{package}-5.4.0.tgz"
        data = verified_input(url, base64.b64decode(digest))
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
            for member in archive:
                if member.isfile() and member.name.endswith(".sol"):
                    name = member.name.removeprefix("package/")
                    files[f"@openzeppelin/{package}/{name}"] = archive.extractfile(member).read().decode()

    # Only submit the import closure. Other OZ contracts target different EVM revisions.
    selected = {}
    while roots:
        name = roots.pop()
        if name in selected:
            continue
        selected[name] = {"content": files[name]}
        for dep in re.findall(r'^import\s+[^;]*?"([^"]+)"', files[name], flags=re.MULTILINE):
            if dep.startswith("."):
                dep = posixpath.normpath(posixpath.join(posixpath.dirname(name), dep))
            roots.append(dep)
    return selected


def compile_fixture(solc):
    version = subprocess.check_output([solc, "--version"], text=True)
    if "0.8.24+commit.e11b9ed9" not in version:
        raise ValueError("Use native Solidity 0.8.24+commit.e11b9ed9")
    standard_input = {
        "language": "Solidity",
        "sources": sources(),
        "settings": {
            "evmVersion": "shanghai",
            "viaIR": True,
            "optimizer": {"enabled": True, "runs": 200},
            "outputSelection": {
                f"contracts/{name}.sol": {name: ["evm.bytecode.object"]} for name in SOURCE_SHA256
            },
        },
    }
    result = json.loads(subprocess.check_output(
        [solc, "--standard-json"], input=json.dumps(standard_input).encode()
    ))
    diagnostics = result.get("errors", [])
    if diagnostics:
        raise ValueError("\n".join(item["formattedMessage"] for item in diagnostics))
    return {
        name: "0x" + result["contracts"][f"contracts/{name}.sol"][name]["evm"]["bytecode"]["object"]
        for name in SOURCE_SHA256
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--solc", default="solc", help="Path to native solc 0.8.24")
    parser.add_argument("--write", action="store_true", help="Replace the fixture instead of checking it")
    args = parser.parse_args()
    result = compile_fixture(args.solc)
    if args.write:
        FIXTURE.parent.mkdir(parents=True, exist_ok=True)
        FIXTURE.write_bytes((json.dumps(result, indent=2) + "\n").encode())
    elif json.loads(FIXTURE.read_bytes()) != result:
        raise ValueError("The rebuilt bytecode differs from the checked-in fixture")
    for name, hex_code in result.items():
        code = bytes.fromhex(hex_code[2:])
        print(name, len(code), "bytes, SHA-256", hashlib.sha256(code).hexdigest())


if __name__ == "__main__":
    main()
