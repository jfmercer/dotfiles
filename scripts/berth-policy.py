#!/usr/bin/env python3
"""Publish the Berth machine policy from chezmoi's Mac hooks."""

import argparse
import base64
from contextlib import ExitStack, contextmanager, suppress
from dataclasses import dataclass
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import unicodedata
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


def valid_key(key):
    if not isinstance(key, str) or not key.startswith("ssh-ed25519 "):
        return False
    encoded = key.split(" ", 1)[1]
    try:
        raw = base64.b64decode(encoded, validate=True)
    except ValueError:
        return False
    header = b"\0\0\0\x0bssh-ed25519\0\0\0\x20"
    return (raw.startswith(header) and len(raw) == len(header) + 32
            and base64.b64encode(raw).decode() == encoded)


def valid_email(email):
    # Berth requires a literal signing principal and rejects empty dot-separated parts.
    return isinstance(email, str) and re.fullmatch(
        r"[A-Za-z0-9_+%-]+(?:\.[A-Za-z0-9_+%-]+)*@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*", email)


def validated(data, chezmoi):
    p = parse(data, chezmoi)
    if (p.keys() - {"schema_version", "managed", "enabled", "activation_id", "git", "ssh", "signing", "workspace", "agents"}
            or type(p.get("schema_version")) is not int or p["schema_version"] != 1
            or type(p.get("enabled")) is not bool or type(p.get("managed", False)) is not bool
            or p["enabled"] != ("activation_id" in p)):
        return None
    # RC1 managed policies predate [git]. Accept those for upgrade.
    if "git" in p:
        git = p["git"]
        if not isinstance(git, dict) or len(git) != 1 or not valid_email(git.get("email")):
            return None
    if "ssh" in p:
        ssh = p["ssh"]
        if not isinstance(ssh, dict) or len(ssh) != 1 or type(ssh.get("forward_agent")) is not bool:
            return None
    if "signing" in p:
        signing = p["signing"]
        if (not isinstance(signing, dict) or len(signing) != 2
                or signing.get("required") is not True or not valid_key(signing.get("public_key"))
                or not p.get("ssh", {}).get("forward_agent")):
            return None
    if "agents" in p:
        agents = p["agents"]
        if not isinstance(agents, dict) or set(agents) != {"codex"}:
            return None
        codex = agents["codex"]
        if (not isinstance(codex, dict) or set(codex) != {"integrations"}
                or type(codex["integrations"]) is not bool
                or (codex["integrations"] and "signing" not in p)):
            return None
    if "workspace" in p:
        workspace = p["workspace"]
        if not isinstance(workspace, dict) or len(workspace) != 1:
            return None
        name = workspace.get("directory")
        if (not isinstance(name, str) or name.startswith("-")
                or any(unicodedata.category(c) == "Cc" for c in name)
                or (name != "." and any(part in ("", ".", "..") for part in name.split("/")))):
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


# Only these destinations can be managed, even if the manifest is edited.
SKILL = ("skills/tdd/SKILL.md", "skills/tdd/tests.md", "skills/tdd/mocking.md")
FILES = ("gitconfig", "allowed_signers", "aliases.zsh", "AGENTS.md", *SKILL)
LEGACY = b"Managed by dotfiles for Berth.\n"


def personal_files(name, email, key):
    if (not name or not name.strip() or any(c in name for c in '\\"\n\r')
            or not valid_email(email)):
        raise ValueError("invalid Git name or signer email")
    root = Path(__file__).resolve().parent.parent
    files = {}
    for name_in_kit in FILES:
        if name_in_kit == "allowed_signers":
            files[name_in_kit] = f"{email} {key}\n".encode()
            continue
        source = root / (".agents" if name_in_kit in SKILL else "scripts/berth-kit") / name_in_kit
        if source.resolve() != source or not source.is_file() or not source.stat().st_size:
            raise ValueError(f"missing or unsafe kit source {source}")
        files[name_in_kit] = source.read_bytes()
    files["gitconfig"] = files["gitconfig"].decode().format(name=name, email=email, key=key).encode()
    return files


def ensure_directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    if not checked(path, directory=True):
        raise ValueError(f"directory disappeared at {path}")


def encode_manifest(hashes):
    return (json.dumps(hashes, sort_keys=True) + "\n").encode()


def ownership(marker):
    if marker in (None, LEGACY):
        return {}
    try:
        hashes = json.loads(marker)
        if (isinstance(hashes, dict) and hashes.keys() == set(FILES)
                and all(isinstance(v, str) and re.fullmatch("[0-9a-f]{64}", v)
                        for v in hashes.values())
                and marker == encode_manifest(hashes)):
            return hashes
    except ValueError:
        pass
    return None


def kit_directories(kit):
    return (kit, kit / "skills", kit / "skills/tdd")


def kit_changes(kit, files):
    activate = files is not None
    for path in kit_directories(kit):
        checked(path, directory=True)
    marker = kit / ".dotfiles-managed"
    previous = read(marker)
    hashes = ownership(previous)
    if hashes is None:
        if activate:
            raise ValueError(f"review modified {marker}")
        print(f"Preserving modified {marker} and kit", file=sys.stderr)
        return {}
    changes = {}
    for name in FILES:
        path = kit / name
        current = read(path)
        if current is not None and hashlib.sha256(current).hexdigest() != hashes.get(name):
            if activate:
                raise ValueError(f"review modified or unmanaged {path}")
            print(f"Preserving modified or unmanaged {path}", file=sys.stderr)
            continue
        target = files[name] if activate else None
        if current != target:
            changes[path] = (current, target)
    target = None
    if activate:
        target = encode_manifest({name: hashlib.sha256(data).hexdigest()
                                  for name, data in files.items()})
    if previous != target:
        changes[marker] = (previous, target)
    return changes


def retire_kit(directory):
    kit = directory / "kit"
    if not checked(kit, directory=True):
        return
    changes = kit_changes(kit, None)
    for path, (old, _) in changes.items():
        if read(path) != old:
            raise ValueError(f"kit changed during retirement at {path}")
        path.unlink()
    if changes:
        for path in reversed(kit_directories(kit)):
            if checked(path, directory=True) and not any(path.iterdir()):
                path.rmdir()


@contextmanager
def interruptible_activation():
    # Defer signals across file replacement, rollback registration and child
    # startup. Only raise asynchronously while we own a child we can reap.
    cancelled = False
    waiting = False

    def cancel(signum, frame):
        nonlocal cancelled
        if not cancelled:
            cancelled = True
            if waiting:
                raise KeyboardInterrupt

    def run(command, *, text=True, timeout=None):
        nonlocal waiting
        if cancelled:
            raise KeyboardInterrupt
        # Completion runs Berth as a grandchild. Stop the entire group
        # before rolling back, even if only the hook received the signal.
        with subprocess.Popen(command, start_new_session=True, stdout=subprocess.PIPE, text=text) as child:
            try:
                waiting = True
                if cancelled:
                    raise KeyboardInterrupt
                output, _ = child.communicate(timeout=timeout)
            except (KeyboardInterrupt, subprocess.TimeoutExpired):
                waiting = False
                with suppress(ProcessLookupError):
                    os.killpg(child.pid, signal.SIGTERM)
                    with suppress(subprocess.TimeoutExpired):
                        child.wait(timeout=1)
                    # A descendant may outlive the shell.
                    os.killpg(child.pid, signal.SIGKILL)
                raise
            finally:
                waiting = False
            if child.returncode:
                raise subprocess.CalledProcessError(child.returncode, command)
            return output

    with ExitStack() as handlers:
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
            previous = signal.signal(sig, cancel)
            handlers.callback(signal.signal, sig, previous)
        yield run


def publish(policy, old, data, files, chezmoi, finish=None):
    if not validated(data, chezmoi):
        raise ValueError("invalid generated policy")
    changes = kit_changes(policy.parent / "kit", files) if files is not None else {}
    # Prepare replacements and rollback copies before touching any live file.
    # The policy is always checked last, even when its bytes haven't changed.
    changes[policy] = (old, data)
    stage = Path(tempfile.mkdtemp(dir=policy.parent, prefix=".stage."))
    try:
        staged = {}
        backups = {}
        for path, (before, after) in changes.items():
            if before != after:
                staged[path] = write_private(stage, "new.", after)
                if before is not None and (path != policy or finish):
                    backups[path] = write_private(stage, "old.", before)
        with ExitStack() as rollback:
            if files is not None:
                for directory in kit_directories(policy.parent / "kit"):
                    if not checked(directory, directory=True):
                        directory.mkdir(mode=0o700)
                        rollback.callback(directory.rmdir)
                        checked(directory, directory=True)
            for path, (before, after) in changes.items():
                if read(path) != before:
                    raise ValueError(f"changed during apply at {path}")
                if before == after:
                    continue
                os.replace(staged[path], path)
                if path != policy or finish:
                    if before is None:
                        rollback.callback(path.unlink, missing_ok=True)
                    else:
                        rollback.callback(os.replace, backups[path], path)
            if finish:
                finish()
            rollback.pop_all()
    finally:
        try:
            shutil.rmtree(stage)
        except OSError:
            print(f"Review private staging files at {stage}", file=sys.stderr)
    if files is None and read(policy) != DISABLED:
        raise ValueError("disablement verification failed")


def installed(home):
    search = [str(home / ".local/bin"), os.environ.get("PATH", os.defpath)]
    # A separate destination may belong to a different machine.
    if home == Path.home():
        search.extend(("/opt/homebrew/bin", "/usr/local/bin"))
    return shutil.which("berth", path=os.pathsep.join(search)) is not None


def backup_policy(policy, old):
    backup = write_private(policy.parent, "config.toml.bak.", old)
    print(f"Berth policy backed up to {backup}", file=sys.stderr)


def require_personal_mac():
    eligible = subprocess.check_output(
        ["chezmoi", "execute-template"],
        input=b'{{ and (eq .chezmoi.os "darwin") (deepEqual (get . "work") false) }}')
    if eligible != b"true":
        raise ValueError("adoption requires a personal Mac with Boolean work: false")


def confirm_adoption(policy):
    print(f"Replace {policy} with managed settings and prepare the personal kit.")
    print("Berth will be enabled with a fresh activation ID. Prior approvals will expire.")
    print("Set ssh.forward_agent = true and require signing with the personal Git key.")
    print("A private backup will be saved alongside the original.")
    print("Type yes to adopt: ", end="", flush=True)
    if sys.stdin.readline().strip() != "yes":
        raise ValueError("adoption cancelled")


@dataclass(frozen=True)
class Identity:
    key: str
    name: str
    email: str


@dataclass(frozen=True)
class Installation:
    arch: str
    host_home: str
    codex_integrations: bool


def provision(home, action, chezmoi, *, identity=None, installation=None):
    activate = action != "revoke"
    adopt = action == "adopt"
    directory = home / ".config/berth"
    for path in (directory.parent, directory):
        if not checked(path, directory=True):
            if adopt:
                raise ValueError("adoption requires a standalone config.toml")
            if not activate and not installed(home):
                return
            ensure_directory(path)
    confirmed = None
    if adopt:
        policy = directory / "config.toml"
        confirmed = read(policy)
        previous = validated(confirmed, chezmoi) if confirmed is not None else None
        if not previous or previous.get("managed"):
            raise ValueError("adoption requires a standalone config.toml")
        confirm_adoption(policy)
        # Classification can change while the prompt is open.
        profile = subprocess.check_output(
            ["chezmoi", "execute-template"],
            input=b'{{ if and (eq .chezmoi.os "darwin") (deepEqual (get . "work") false) }}'
                  b'{{ list .signing_key .git_name .email | toJson }}{{ end }}')
        if not profile:
            raise ValueError("adoption requires a personal Mac with Boolean work: false")
        identity = Identity(*json.loads(profile))
    # Berth writers lock the directory because publication replaces the file.
    fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Berth policy is locked by another writer") from None
        if not checked(directory, directory=True) or not os.path.samestat(os.fstat(fd), directory.stat()):
            raise ValueError("Berth directory changed during apply")
        reconcile(home, directory, activate, chezmoi, confirmed=confirmed,
                  identity=identity, installation=installation)
    finally:
        os.close(fd)


def reconcile(home, directory, activate, chezmoi, *, confirmed, identity, installation):
    policy = directory / "config.toml"
    old = read(policy)
    previous = validated(old, chezmoi) if old is not None else None
    if activate:
        if old is not None and not previous:
            raise ValueError("repair malformed config.toml before applying")
        if confirmed is not None:
            if old != confirmed:
                raise ValueError("policy changed during adoption")
            backup_policy(policy, old)
            identifier = uuid.uuid4()
        elif previous and not previous.get("managed"):
            raise ValueError("standalone config.toml requires explicit adoption")
        else:
            identifier = (previous or {}).get("activation_id") or uuid.uuid4()
        key, email = identity.key, identity.email
        if not valid_key(key):
            raise ValueError("invalid signing_key")
        opt_in = "agents.codex.integrations = true\n" if installation and installation.codex_integrations else ""
        data = (f'schema_version = 1\nenabled = true\nmanaged = true\n'
                f'activation_id = "{identifier}"\n'
                f'{opt_in}\n[git]\nemail = "{email}"\n'
                f'\n[signing]\nrequired = true\npublic_key = "{key}"\n'
                '[ssh]\nforward_agent = true\n').encode()
        if previous and "workspace" in previous:
            workspace = json.dumps(previous["workspace"]["directory"], ensure_ascii=False)
            data += f'\n[workspace]\ndirectory = {workspace}\n'.encode()
        files = personal_files(name=identity.name, email=email, key=key)
        if confirmed is not None:
            publish(policy, old, data, files, chezmoi)
            return

        # Stage the trusted bytes first. Version and static completion do not
        # acquire the policy lock. Keep it through both so revocation cannot
        # race execution.
        scripts = Path(__file__).parent
        prepare = runpy.run_path(str(scripts / "berth-install.py"))["prepare"]
        try:
            with interruptible_activation() as run, prepare(home, installation.arch, run) as install:
                active = previous and previous["enabled"]
                if active:
                    install()

                def finish():
                    if not active:
                        install()
                    run(["bash", scripts / "berth-completions.sh", home, installation.host_home, "install"])

                publish(policy, old, data, files, chezmoi, finish)
        except (TypeError, KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
            raise ValueError(f"Berth installation failed. {error}") from error
        return

    # Leave valid disabled files byte-for-byte intact, including standalone ones.
    if old is None:
        revoke = installed(home)
    else:
        revoke = not previous or previous["enabled"]
        if revoke and (not previous or not previous.get("managed")):
            backup_policy(policy, old)
    if revoke:
        publish(policy, old, DISABLED, None, chezmoi)
    try:
        retire_kit(directory)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"Berth is inactive. Review the remaining kit. {error}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("adopt", help="take over standalone settings on a personal Mac")
    for name in ("activate", "revoke"):
        hook = actions.add_parser(name)
        hook.add_argument("home", type=Path)
        hook.add_argument("chezmoi")
        if name == "activate":
            hook.add_argument("--codex-integrations", action="store_true")
            for field in ("key", "name", "email", "arch", "host_home"):
                hook.add_argument(field)
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.action == "adopt":
            require_personal_mac()
            provision(Path.home(), args.action, "chezmoi")
        elif args.action == "activate":
            provision(args.home, args.action, args.chezmoi,
                      identity=Identity(args.key, args.name, args.email),
                      installation=Installation(args.arch, args.host_home, args.codex_integrations))
        else:
            provision(args.home, args.action, args.chezmoi)
    except KeyboardInterrupt:
        sys.exit("Berth operation interrupted")
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        warning = "revocation failed, old policy may still be active" if args.action == "revoke" else f"{args.action} failed"
        sys.exit(f"Berth {warning}. Check ~/.config/berth/config.toml. {error}")
