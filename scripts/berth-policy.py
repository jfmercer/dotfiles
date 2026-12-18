#!/usr/bin/env python3
"""Publish the minimal Berth machine policy from chezmoi's Mac hooks."""

import argparse
import base64
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import uuid

DISABLED = b"schema_version = 1\nenabled = false\nmanaged = true\n"


def parse(data, chezmoi):
    try:
        import tomllib
    except ImportError:
        # Apple's Python 3.9 lacks tomllib. Reuse the running chezmoi's
        # TOML parser. Keep input out of argv and never interpret it as code.
        encoded = base64.b64encode(data).decode()
        template = ('{{ $p := "' + encoded + '" | b64dec | fromToml }}'
                    '{{ if kindIs "int64" (get $p "schema_version") }}{{ $p | toJson }}{{ else }}{}{{ end }}')
        result = subprocess.run(
            [chezmoi, "-c", "/dev/null", "--config-format", "yaml",
             "-S", "/var/empty", "execute-template"],
            input=template.encode(), capture_output=True)
        if result.returncode:
            if b"error calling fromToml" in result.stderr:
                return {}
            raise ValueError("cannot run chezmoi TOML validation")
        return json.loads(result.stdout)

    try:
        return tomllib.loads(data.decode())
    except ValueError:
        return {}


def validated(data, chezmoi):
    p = parse(data, chezmoi)
    if (p.keys() - {"schema_version", "managed", "enabled", "activation_id", "ssh"}
            or type(p.get("schema_version")) is not int or p["schema_version"] != 1
            or type(p.get("enabled")) is not bool or type(p.get("managed", False)) is not bool
            or p["enabled"] != ("activation_id" in p)):
        return None
    if "ssh" in p:
        ssh = p["ssh"]
        if not isinstance(ssh, dict) or len(ssh) != 1 or type(ssh.get("forward_agent")) is not bool:
            return None
    if p["enabled"]:
        try:
            identifier = uuid.UUID(str(p["activation_id"]))
        except ValueError:
            return None
        if not identifier.int or str(identifier) != p["activation_id"]:
            return None
    return p


def checked(path, directory=False):
    """Check each parent before descending. Only .config may be shared for reading."""
    try:
        info = path.lstat()
    except FileNotFoundError:
        return False
    mode = stat.S_IMODE(info.st_mode)
    if directory:
        safe = stat.S_ISDIR(info.st_mode) and (
            not mode & 0o022 if path.name == ".config" else mode == 0o700)
    else:
        safe = stat.S_ISREG(info.st_mode) and mode == 0o600 and info.st_nlink == 1
    if not safe or info.st_uid != os.getuid():
        raise ValueError(f"unsafe path, ownership or permissions at {path}")
    if sys.platform == "darwin":
        # Match Berth's refusal of extended ACLs, even on mode 0600 files.
        listing = subprocess.check_output(["/bin/ls", "-lde", str(path)])
        if len(listing.splitlines()) != 1:
            raise ValueError(f"check extended permissions at {path}")
    return True


def read(path):
    return path.read_bytes() if checked(path) else None


def write_private(directory, prefix, data):
    with tempfile.NamedTemporaryFile(dir=directory, prefix=prefix, delete=False) as temp:
        path = Path(temp.name)
        try:
            temp.write(data)
            temp.flush()
            os.fsync(temp.fileno())
            if read(path) != data:
                raise ValueError(f"cannot verify {path}")
        except Exception:
            path.unlink()
            raise
    return path


# A minimal kit until the personal files ship. Only this exact marker is ours.
MARKER = b"Managed by dotfiles for Berth.\n"


def ensure_directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    if not checked(path, directory=True):
        raise ValueError(f"directory disappeared at {path}")


def reconcile_kit(directory, activate):
    kit = directory / "kit"
    if not checked(kit, directory=True):
        if not activate:
            return
        ensure_directory(kit)
    marker = kit / ".dotfiles-managed"
    current = read(marker)
    if activate:
        if current is None:
            staged = write_private(kit, ".stage.", MARKER)
            try:
                os.replace(staged, marker)
            finally:
                staged.unlink(missing_ok=True)
        elif current != MARKER:
            raise ValueError(f"review modified {marker}")
    elif current == MARKER:
        marker.unlink()
        if not any(kit.iterdir()):
            kit.rmdir()
    elif current is not None:
        print(f"Preserving modified {marker}", file=sys.stderr)


def publish(policy, old, data, activate, chezmoi):
    if not validated(data, chezmoi):
        raise ValueError("invalid generated policy")
    candidate = write_private(policy.parent, ".candidate.", data)
    try:
        if activate:
            reconcile_kit(policy.parent, True)
        if read(policy) != old:
            raise ValueError("policy changed during apply")
        if old == data:
            candidate.unlink()
            return
        # The candidate has already been read back. Commit activation last,
        # with no fallible verification or cleanup after the rename.
        os.replace(candidate, policy)
    except Exception:
        candidate.unlink(missing_ok=True)
        raise
    if not activate and read(policy) != DISABLED:
        raise ValueError("disablement verification failed")


def installed(home):
    search = [str(home / ".local/bin"), os.environ.get("PATH", os.defpath)]
    # A separate destination may belong to a different machine.
    if home == Path.home():
        search.extend(("/opt/homebrew/bin", "/usr/local/bin"))
    return shutil.which("berth", path=os.pathsep.join(search)) is not None


def provision(home, activate, chezmoi):
    directory = home / ".config/berth"
    policy = directory / "config.toml"
    for path in (directory.parent, directory):
        if not checked(path, directory=True):
            if not activate and not installed(home):
                return
            ensure_directory(path)
    old = read(policy)
    previous = validated(old, chezmoi) if old is not None else None
    if activate:
        if old is not None and not previous:
            raise ValueError("repair malformed config.toml before applying")
        if previous and not previous.get("managed"):
            raise ValueError("standalone config.toml requires explicit adoption")
        identifier = (previous or {}).get("activation_id") or uuid.uuid4()
        data = (f'schema_version = 1\nenabled = true\nmanaged = true\n'
                f'activation_id = "{identifier}"\n').encode()
        publish(policy, old, data, True, chezmoi)
        return

    # Leave valid disabled files byte-for-byte intact, including standalone ones.
    if old is None:
        revoke = installed(home)
    else:
        revoke = not previous or previous["enabled"]
        if revoke and (not previous or not previous.get("managed")):
            backup = write_private(directory, "config.toml.bak.", old)
            print(f"Berth policy backed up to {backup}", file=sys.stderr)
    if revoke:
        publish(policy, old, DISABLED, False, chezmoi)
    try:
        reconcile_kit(directory, False)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"Berth is inactive. Review the remaining kit. {error}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("activate", "revoke"))
    parser.add_argument("home", type=Path)
    parser.add_argument("chezmoi")
    args = parser.parse_args()
    os.umask(0o077)
    activate = args.action == "activate"
    try:
        provision(args.home, activate, args.chezmoi)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        warning = "activation failed" if activate else "revocation failed, old policy may still be active"
        sys.exit(f"Berth {warning}. Check ~/.config/berth/config.toml. {error}")
