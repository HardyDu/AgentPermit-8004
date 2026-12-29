"""Install verified libraries and x64 Windows/Linux tools in the project only."""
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
    if sys.platform in ("win32", "linux") and platform.machine().lower() in ("amd64", "x86_64"):
        suffix = ".exe" if sys.platform == "win32" else ""
        target = "" if sys.platform == "win32" else "-linux"
        for name in ("forge", "cast", "anvil"):
            with tarfile.open(archive(name + target), "r:gz") as package:
                binary = package.extractfile(f"package/bin/{name}{suffix}").read()
                install(BIN / (name + suffix), binary)
        install(BIN / ("solc" + suffix), archive("solc" + target).read_bytes())
        if sys.platform == "linux":
            for name in ("forge", "cast", "anvil", "solc"):
                (BIN / name).chmod(0o755)
            print("Verified Linux tools. Run: source tools/use-foundry.sh")
        else:
            print("Verified Windows tools. Run: . ./tools/Use-Foundry.ps1")
    else:
        print("Use Foundry 1.7.1 and solc 0.8.24 for this platform.")


if __name__ == "__main__":
    main()
