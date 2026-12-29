"""Install verified dependencies locally. On Windows x64 also install Foundry and solc."""
import hashlib
import json
import platform
import sys
import tarfile
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOCK = json.loads((ROOT / "tools/dependencies.lock.json").read_text("utf-8"))
CACHE = ROOT / ".local/dist"
BIN = ROOT / ".local/bin"


def archive(name):
    record = LOCK[name]
    path = CACHE / name
    if not path.exists():
        print(f"Downloading {name} {record['version']}", flush=True)
        with urllib.request.urlopen(record["url"], timeout=120) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != record["sha256"]:
            raise ValueError(f"Download digest mismatch for {name}")
        path.write_bytes(data)
    if hashlib.sha256(path.read_bytes()).hexdigest() != record["sha256"]:
        raise ValueError(f"Unexpected cached digest for {path}")
    return path


def install(path, data):
    if path.exists():
        if path.read_bytes() != data:
            raise ValueError(f"Refusing to overwrite modified dependency: {path}")
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def library(name, folder):
    with zipfile.ZipFile(archive(name)) as sources:
        prefix = name + "-" + LOCK[name]["commit"] + "/"
        for item in sources.namelist():
            if not item.startswith(prefix) or item.endswith("/"):
                continue
            rel = item[len(prefix):]
            if rel.startswith(folder + "/") or rel.startswith("LICENSE"):
                install(ROOT / "lib" / name / rel, sources.read(item))
    print(f"{name} {LOCK[name]['version']} verified")


def main():
    CACHE.mkdir(exist_ok=True, parents=True)
    library("forge-std", "src")
    library("openzeppelin-contracts", "contracts")
    if sys.platform == "win32" and platform.machine().lower() in ("amd64", "x86_64"):
        for name in ("forge", "cast", "anvil"):
            with tarfile.open(archive(name), "r:gz") as package:
                binary = package.extractfile(f"package/bin/{name}.exe").read()
                install(BIN / (name + ".exe"), binary)
        install(BIN / "solc.exe", archive("solc").read_bytes())
        print("Verified Windows tools. Run: . ./tools/Use-Foundry.ps1")
    else:
        print("Use Foundry 1.7.1 and solc 0.8.24 for this platform.")


if __name__ == "__main__":
    main()
