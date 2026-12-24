"""Install the reviewed Mac pin before completion generation and activation."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def install(home, arch):
    pin = json.loads(Path(__file__).with_name("berth-pin.json").read_text())
    if pin == {}:
        return
    version = pin["version"]
    digest = pin["sha256"][arch]
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]*", version) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise ValueError("invalid pin")
    binary = home / ".local/bin/berth"
    binary.parent.mkdir(parents=True, exist_ok=True)
    receipt = binary.with_name(".berth.sha256")
    if receipt.is_symlink() or (receipt.exists() and not receipt.is_file()):
        raise ValueError(f"move the unexpected entry at {receipt} aside")
    if binary.is_symlink() or (binary.exists() and not binary.is_file()):
        raise ValueError(f"move the unexpected entry at {binary} aside")
    previous = hashlib.sha256(binary.read_bytes()).hexdigest() if binary.exists() else None
    if previous == digest:
        verify_version(binary, version)
        return
    if previous and (not receipt.is_file() or receipt.read_text().strip() != previous):
        raise ValueError(f"move the unmanaged or modified binary at {binary} aside first")
    with tempfile.TemporaryDirectory(dir=binary.parent) as stage:
        candidate = Path(stage) / "berth"
        if "BERTH_ARTIFACT" in os.environ:
            shutil.copyfile(os.environ["BERTH_ARTIFACT"], candidate)
        else:
            url = (f"https://github.com/jfmercer/berth/releases/download/{version}/"
                   f"berth-{version}-darwin-{arch}")
            subprocess.run([
                "curl", "-fsSL", "--retry", "5", "--retry-all-errors", "--connect-timeout", "15",
                url, "--output", candidate,
            ], check=True)
        if hashlib.sha256(candidate.read_bytes()).hexdigest() != digest:
            raise ValueError("SHA-256 mismatch")
        candidate.chmod(0o755)
        verify_version(candidate, version)
        record = Path(stage) / "receipt"
        record.write_text(digest + "\n")
        candidate.replace(binary)
        record.replace(receipt)


def verify_version(binary, version):
    actual = subprocess.check_output([binary, "version"], text=True, timeout=15).strip()
    if actual != f"berth {version} (machine schema 1)":
        raise ValueError("unexpected executable version or machine schema")


if __name__ == "__main__":
    try:
        install(Path(sys.argv[1]), sys.argv[2])
    except (TypeError, KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"Berth installation failed. Check the Mac pin and artifact. {error}")
