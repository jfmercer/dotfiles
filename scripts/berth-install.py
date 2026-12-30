"""Stage a reviewed Mac pin without invoking Berth until activation."""

from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def download(version, arch, candidate, run):
    # Noninteractive chezmoi sessions may lack Homebrew on PATH.
    search = os.pathsep.join((os.environ.get("PATH", os.defpath), "/opt/homebrew/bin", "/usr/local/bin"))
    gh = shutil.which("gh", path=search)
    if not gh:
        raise ValueError("Install GitHub CLI (gh) or set BERTH_ARTIFACT to a local release binary")
    asset = f"berth-{version}-darwin-{arch}"
    try:
        run([gh, "release", "download", version, "--repo", "github.com/jfmercer/berth",
             "--pattern", asset, "--output", candidate])
    except subprocess.CalledProcessError as error:
        raise ValueError(
            f"Could not download {asset}. Check 'gh auth status' and access to jfmercer/berth, "
            "or set BERTH_ARTIFACT to a local release binary"
        ) from error


@contextmanager
def prepare(home, arch, run=subprocess.check_output):
    pin = json.loads(Path(__file__).with_name("berth-pin.json").read_text())
    if pin == {}:
        yield lambda: None
        return
    version = pin["version"]
    digest = pin["sha256"][arch]
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]*", version) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise ValueError("invalid pin")
    binary = home / ".local/bin/berth"
    binary.parent.mkdir(parents=True, exist_ok=True)
    receipt = binary.with_name(".berth.sha256")
    for path in (receipt, binary):
        if path.is_symlink() or (path.exists() and not path.is_file()):
            raise ValueError(f"move the unexpected entry at {path} aside")
    previous = hashlib.sha256(binary.read_bytes()).hexdigest() if binary.exists() else None
    if previous == digest:
        yield lambda: verify_version(binary, version, run)
        return
    if previous and (not receipt.is_file() or receipt.read_text().strip() != previous):
        raise ValueError(f"move the unmanaged or modified binary at {binary} aside first")
    stage = Path(tempfile.mkdtemp(dir=binary.parent))
    try:
        candidate = stage / "berth"
        if "BERTH_ARTIFACT" in os.environ:
            shutil.copyfile(os.environ["BERTH_ARTIFACT"], candidate)
        else:
            download(version, arch, candidate, run)
        if hashlib.sha256(candidate.read_bytes()).hexdigest() != digest:
            raise ValueError("SHA-256 mismatch")
        candidate.chmod(0o755)

        def install():
            verify_version(candidate, version, run)
            record = stage / "receipt"
            record.write_text(digest + "\n")
            candidate.replace(binary)
            record.replace(receipt)

        yield install
    finally:
        # Publication may already have committed, or an install error may be pending.
        try:
            shutil.rmtree(stage)
        except OSError:
            print(f"Review private staging files at {stage}", file=sys.stderr)


def verify_version(binary, version, run):
    actual = run([binary, "version"], text=True, timeout=15).strip()
    if actual != f"berth {version} (machine schema 1)":
        raise ValueError("unexpected executable version or machine schema")


if __name__ == "__main__":
    try:
        with prepare(Path(sys.argv[1]), sys.argv[2]) as install:
            install()
    except (TypeError, KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"Berth installation failed. Check the Mac pin and artifact. {error}")
