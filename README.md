# My Dotfiles
These are my dotfiles, managed by [chezmoi](https://github.com/twpayne/chezmoi).

## Getting started

On a personal Mac, first [verify the private Berth release](#install-or-roll-back-berth) and export `BERTH_ARTIFACT` with the absolute path to the verified binary. This release supports Apple Silicon only.

Run either command to install the dotfiles with the [convenience script](./scripts/install_dotfiles.sh).

`wget`
```bash
bash -c "$(wget -qO- https://raw.githubusercontent.com/jfmercer/dotfiles/master/scripts/install_dotfiles.sh)"
```

`curl`:
```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/jfmercer/dotfiles/master/scripts/install_dotfiles.sh)"
```
## Convenience script

The [getting started](#getting-started) step used the [convenience script](./scripts/install_dotfiles.sh) to install this dotfiles. There are some extra options that you can use to tweak the installation if you need.

It supports some environment variables:

- `DOTFILES_REPO_HOST`: Defaults to `https://github.com`.
- `DOTFILES_USER`: Defaults to `jfmercer`.
- `DOTFILES_BRANCH`: Defaults to `master`.
- `DOTFILES_FORCE_RESET`: Unset by default. When the source directory already exists, the installer does a fast-forward-only pull and **refuses to run if there are local changes**. Set this to `1` to discard local commits and untracked files instead (`git reset --hard` + `git clean -fdx`). Used by CI, which wants a clean slate.

For example, you can use it to clone and install the dotfiles repository at the `beta` branch with:

```console
DOTFILES_BRANCH=foobar /usr/bin/env bash -c "$(curl -fsSL https://raw.githubusercontent.com/jfmercer/dotfiles/master/scripts/install_dotfiles.sh)"
```

## What the install command trusts

The `curl | bash` one-liner above executes code fetched over the network before you have read it. Specifically it trusts:

- `raw.githubusercontent.com` to serve an honest `scripts/install_dotfiles.sh`,
- `get.chezmoi.io` to serve an honest chezmoi installer — the version it installs is pinned in `install.sh`, so a compromised endpoint cannot silently substitute a different chezmoi, but the installer script itself is unpinned,
- Homebrew's `install.sh` from `HEAD` (macOS only).

Everything downstream of that *is* pinned and verified: all `.chezmoiexternal.yaml` entries carry a `checksum.sha256`, and the Linux install script verifies lazygit's release checksum, pinned checksums for the delta, navi and tree-sitter release binaries, and the eza and Charm signing keys' fingerprints before using any of them.

If that residual trust is not acceptable, clone the repo over SSH and run `./install.sh` directly instead of piping anything into a shell.

## Docker Sandboxes and Berth

Install Docker Sandboxes manually when you want to use it. For the first personal Mac apply,
[prepare the private Berth artifact](#install-or-roll-back-berth). Docker and 1Password are optional during installation.
On macOS, only a Boolean `work: false` in the generated chezmoi config
qualifies. Noninteractive initialization defaults to false. Linux skips
these steps entirely.

On each personal Mac apply with `sbx` installed, chezmoi enables
`clipboard.textCopy` for copying text to the Mac and `clipboard.imagePaste`
for pasting screenshots into sandboxes. These global preferences are
restored even when the 1Password agent is unavailable. The daemon is
never restarted automatically.

At the end of a personal Mac apply, chezmoi stages a private kit under
`~/.config/berth/kit/` before publishing `~/.config/berth/config.toml`.
The policy explicitly permits SSH agent forwarding and requires signing
with the shared public `signing_key`. Chezmoi uses the same `email` for
[`git.email` in machine policy](https://github.com/jfmercer/berth/blob/master/docs/configuration.md),
the kit's `gitconfig` and `allowed_signers`. If the address is missing or
invalid, correct `data.email` in `~/.config/chezmoi/chezmoi.yaml` and run
`chezmoi apply` again. Reapplying adds the missing signer email to RC1
managed policies and retains the activation ID. Berth versions without
signing support may block launch.

### Enable Berth Codex integrations

On a personal Mac with a compatible Berth build (v0.1.0-rc4 or later),
set `berth_codex_integrations: true` under `data` in your private chezmoi
config. Review [one-time setup and credential scope](https://github.com/jfmercer/berth/blob/master/docs/operations.md#codex-integrations)
first. Every new Codex task can use Linear, GitHub SSH and the existing
GitHub CLI login across repositories. The signing key does not restrict
other forwarded identities. Only Boolean true enables this setting.

After applying, confirm `agents.codex.integrations=true` with
`berth config show`. Run `berth codex` in a main checkout. Before removing
the opt-in or downgrading, recover work, verify restores, stop integrated
guests and retire their Docker bindings. Removing the setting alone
blocks integrated recovery and leaves existing credentials active.

### Berth kit staging

The kit includes `allowed_signers` for the guest's `~/.config/git/allowed_signers`,
`aliases.zsh`, portable `AGENTS.md` instructions and the TDD skill. Applying
stages these files locally. Guest installation depends on Berth support.

The private `.dotfiles-managed` manifest records the last installed file
hashes. A local edit or a collision blocks refresh. Save your changes
elsewhere and move the conflicting file aside before retrying. Retirement
keeps edited and unexpected files.

If the policy is malformed, repair it first. Standalone
files require explicit adoption. Automatic adoption is unavailable.
Check ownership, remove unsafe links and use 0700 for Berth directories
and 0600 for files if apply reports permission errors.

### Install or roll back Berth

The release candidate pinned in `scripts/berth-pin.json` targets personal Apple Silicon Macs. Berth v0.2.0-rc2 is private and has no Intel asset. The installer's public download URL cannot fetch it. For an approved rollout, save the previous verified executable, receipt and compatible policy first. Before running the bootstrap script, confirm `uname -m` prints `arm64`. Install Xcode Command Line Tools (`xcode-select --install`) and wait for setup to finish. For an authenticated download, install [GitHub CLI](https://cli.github.com/) and Go (for `go version -m`) first. Use an account with read access to private Berth. Run `gh auth login --hostname github.com` if needed, then confirm access with `gh repo view jfmercer/berth`.

```sh
dir=$(mktemp -d) &&
  gh release download v0.2.0-rc2 --repo jfmercer/berth --dir "$dir"
```

Before execution, check the [release](https://github.com/jfmercer/berth/releases/tag/v0.2.0-rc2) and its asset digests against the trusted build record. Verify the signature with `codesign --verify` and confirm `go version -m` reports revision `f406b9924ee13136525da9185290440f59968b8b` and `vcs.modified=false`. Stop on any mismatch.

Alternatively, verify the download on a trusted Mac with access, then transfer the verified binary privately. Set `dir` to its absolute containing directory on the new Mac. Both routes require this local check against the reviewed pin. Stop if it fails.

```sh
file="$dir/berth-v0.2.0-rc2-darwin-arm64"
printf '%s  %s\n' 260931c78de6ed922f29493353f6310cc5ea6f52ca8d46aa73dce2f715e39c83 "$file" |
  shasum -a 256 -c - && export BERTH_ARTIFACT="$file"
```

Run the [bootstrap](#getting-started) in that same shell, selecting personal use. Only Berth installation is offline. Bootstrap still needs network access for other dependencies. For an existing checkout with the approved pin, run

```sh
BERTH_ARTIFACT="$dir/berth-v0.2.0-rc2-darwin-arm64" chezmoi apply
```

Check `berth version` for `berth v0.2.0-rc2 (machine schema 1)`, then run `berth config validate` and `berth doctor`. A failed download or SHA-256 check stops activation. Work and unclassified Macs revoke independently of the pin.

Keep private candidates in a disposable checkout. For a development build there, set `version` to its exact version and map the architecture under `sha256` to the trusted build digest.

Use `bin/bump-deps --only berth --apply` for the latest stable release or `bin/bump-deps --berth-tag TAG --apply` for a specific release, including candidates and deliberate downgrades. Review the recorded SHA-256 digests against the build record before applying. The release tag must match the executable version. Both weekly Dotfiles commands use `--public-only`. Private Berth CI compares the public master pin with stable release metadata weekly and reports drift or lookup failures there. Public macOS installation jobs use a disposable fixture and matching test pin.

Installation stages the executable next to `~/.local/bin/berth`, verifies its digest before running `version`, and replaces it atomically. For an already active Mac, the installer checks the version and machine schema before publishing new policy fields. For a fresh activation or a return from work mode, the final hook publishes the kit and active policy before invoking Berth, including for version checks and Zsh completion generation. A failed check or generation restores the prior policy and kit under the policy lock. A retry after revocation issues another fresh ID.

An exact match needs no network or Go. Move an unmanaged or edited binary aside before retrying. The adjacent `.berth.sha256` records the last install.

Before rollback, preserve task data and clones. Stop if the previous build cannot safely recover every unfinished task. Restore the earlier reviewed pin and compatible policy templates together. Returning to `{}` leaves the executable in place, so restore the previous verified binary and its receipt (or prior absence) separately. Reapply, then run `berth config validate` and `berth doctor`. Never restore a retired activation ID.

### Adopt standalone Berth settings

On a personal Mac, run the following from the dotfiles source directory.

```sh
python3 -I scripts/berth-policy.py adopt
```

Review the changes and type `yes` to continue. Adoption saves a private
`config.toml.bak.*` beside the original, prepares the kit and enables
managed policy even if Berth was disabled. It enables SSH agent forwarding, requires
signing with the personal Git key and starts a fresh activation, so prior
approvals expire.
Any other response cancels. If adoption fails, the original policy stays
in place. After adoption, rerun `chezmoi apply` to finish setup.

### Retire a personal Mac

1. Recover uncommitted work and export anything you need while you still
   have access. Stop running agents and workloads separately through Docker
   Sandboxes. Revocation leaves sessions, sandbox copies, clones and task
   records intact.
2. Set `data.work` to Boolean `true` in `~/.config/chezmoi/chezmoi.yaml`
   and run a full `chezmoi apply`. Editing the classification alone leaves
   the old policy effective. The first Mac hook revokes access before
   Homebrew. If apply fails, verify that `~/.config/berth/config.toml`
   says `enabled = false` or is absent. Treat a failed backup or replacement
   as potentially active access until you verify it.
3. Review private `config.toml.bak.*` files beside the policy for standalone
   or malformed settings, and any modified or unexpected kit files left in
   place. Never restore an old activation ID. Returning to personal mode
   with a fresh apply after managed disablement creates a new ID.
4. Review Docker's global preferences manually. Restore your previous text
   copy and image paste settings, and undo the SSH override below if needed.
   Apply makes no Docker calls on work or unclassified Macs.

### 1Password SSH agent

On Macs with `work: false`, run `chezmoi apply` with `sbx` installed and the
1Password SSH agent running. If `ssh.agentSocketPath` is empty, chezmoi sets
it to the 1Password socket for all local Docker Sandboxes. Each apply reports
and preserves any other configured socket. It leaves your shell's
`SSH_AUTH_SOCK`, Docker's forwarding toggle and running sessions alone.

If the socket changed, run `sbx daemon restart` when you can interrupt
existing sessions. Check identities inside a sandbox with `ssh-add -l`.
Sandbox processes can request signatures, so choose **Per key, per request**
in 1Password's SSH agent settings if you want to approve each use.

To restore Docker's default client agent selection, run
`sbx settings unset ssh.agentSocketPath` and restart the daemon. The next
eligible apply will fill the empty setting again. To disable forwarding
entirely, use `sbx settings set ssh.agentForwardingEnabled false`.

## Troubleshooting

### Debug Installation
Add `DOTFILES_DEBUG=true` to get debug output during the installation.

## nvim

Neovim is the default editor: `$VISUAL`/`$EDITOR`, git's `core.editor`, and the
`v` / `ev` / `egc` / `egi` aliases all invoke `nvim`. Its config is the
[LazyVim](https://www.lazyvim.org/) starter in `dot_config/nvim/`, with one
local change — `jk` is `ESC` in insert mode. The leader is `<Space>`, which is
LazyVim's default and so is not set anywhere here. `ev` opens the config;
project work still happens in Zed (`c` / `erc`). Note vim's leader, below, is
still `,`.

## vim

Still installed, still configured as below, but nothing points at it by default
any more — type `vim` to get it. Its config is entirely separate from Neovim's:
nvim does not read `~/.vimrc`, and `~/.vim` is not on its `runtimepath`.

#### Key Mappings

* `ESC` is now `jk`. This will save your left pinky from a premature death.
* `F4` toggles paste.
* `F3` toggles NERDTree.
* `,ev` edits your vimrc. The mnemonic is 'e'dit 'v'imrc.
* `,sv` sources your vimrc. The mnemonic is 's'ource 'v'imrc.

The `,ev` / `,sv` mappings above are vim's own, and still reach `~/.vimrc`. The
shell alias `ev` is a different thing: it now opens Neovim's config.

### Plugins

##### [Fugitive](https://github.com/tpope/vim-fugitive)
To quote Tim Pope, it's "a Git wrapper so awesome, it should be illegal."
##### [Surround](https://github.com/tpope/vim-surround)
This handles the surrounding of text objects with parentheses, brackets, quotes, tags, etc.
Use `cs`, `ds`, `ys`, & `yss`. See [the documentation](https://github.com/tpope/vim-surround#surroundvim) or run `:help surround`.
##### [NERDTree](https://github.com/scrooloose/nerdtree)
A file tree explorer. Basically, the project drawer you may be missing from Textmate and Sublime Text.
##### [NERD Commenter](https://github.com/scrooloose/nerdcommenter)
This makes commenting much easier. Select something, `[count]<leader>cc`, done.
##### [Easy Motion](https://github.com/Lokaltog/vim-easymotion)
Easy Motion makes it much, much easier to move the cursor around the screen. See @Lokaltog's [introduction](https://github.com/Lokaltog/vim-easymotion#introduction) for details. The short version: hit `<Leader><Leader>` followed by a motion key (say, `<Leader><Leader>w`) and then watch the magic happen.
##### [vim-airline](https://github.com/bling/vim-airline)
A beautiful and very useful vim status line. For this to work properly, you may have to install Powerline-ready fonts, four of which [may be found here](https://github.com/jfmercer/mad/tree/master/fonts).
##### [vim-monokai](https://github.com/sickill/vim-monokai)
Adds the monokai color scheme.
##### [delimitMate](https://github.com/Raimondi/delimitMate)
Provides insert mode auto-completion for quotes, parentheses, brackets, etc.

### A Note on Go Templates

Apparently, `{{-` strips leading whitespace, `-}}` strips trailing whitespace, and both `{{` and `}}` do neither.

## GitHub branch protection

[The reviewed master ruleset](.github/rulesets/master.json) follows the default
branch. It requires signed commits, linear history and squash-only PRs. It
dismisses stale approvals, requires zero approvals and lists no required checks.
It blocks creation, deletion and force pushes. Leave **Restrict updates** off
and the bypass list empty so compliant PRs can merge.

Run `scripts/master-ruleset check` with Python 3 and GitHub CLI authenticated
to github.com. It reads jfmercer/dotfiles, prints a diff from GitHub to Git
and exits nonzero on drift, a missing ruleset or an API error. Repository
metadata read access is enough for the visible rules. GitHub can hide bypass
actors from read-only callers. A warning means the comparison is partial.
Use repository **Administration: write** for a complete check and for changes.
See [GitHub's ruleset API](https://docs.github.com/en/rest/repos/rules).

[Master ruleset drift](.github/workflows/master-ruleset.yaml) runs on pushes
to master, daily at 06:17 UTC and from **Actions → Master ruleset drift →
Run workflow**. It has read-only access and cannot verify hidden bypass
actors. Run the same check with write access after settings changes and
confirm GitHub returns an empty `bypass_actors` array.

### Activation and verification

[Ruleset 29938760](https://github.com/jfmercer/dotfiles/rules/29938760)
is pinned in [.github/rulesets/master.id](.github/rulesets/master.id).
Keep repository merges squash-only. The initial comparison with write
access confirmed the full policy and empty bypass list while classic
protection remained active. Do not import a second copy.

Before removing classic protection, verify an ordinary PR and a
[signed weekly dependency PR](docs/dependency-merge.md) both squash-merge
without bypass. Match each landed SHA to a passing master rule suite.
Check `gh api repos/jfmercer/dotfiles/rules/branches/master` before and
after removal. Confirm all seven rules come from the pinned ID, including
`pull_request` to block direct pushes. Repeat the write-access comparison.

A squash creates one new commit. Run `git delete-local-merged --dry-run`
from updated master. Multi-commit branches often lack individual patch
matches, so inspect the merged PR and any extra local commits before
cleaning up a retained branch manually.

### Reconciliation and rollback

Review the diff and save the current ruleset export before running
`scripts/master-ruleset apply`. This replaces the existing pinned ruleset,
including visible bypass actors, and reads it back to verify the change.
It never creates a ruleset or changes the branch selection. Resolve identity
or targeting discrepancies manually before retrying. If verification fails,
inspect GitHub before assuming the write failed.

Reverting Git alone leaves GitHub unchanged. To restore a previous reviewed
policy, check out its policy and validator, verify the same ruleset ID, review
the diff and apply again. To undo the migration, restore and verify classic
protection **before** disabling the ruleset, then restore prior merge settings.
Use the saved classic settings in Settings → Branches for `master`. Restore
signed commits, PRs with zero approvals and strict status checks with no
named checks. Leave force pushes and deletions off. Compare
`gh api repos/jfmercer/dotfiles/branches/master/protection` with the backup,
including `required_signatures.enabled`, before switching enforcement off.

## Credits

I have borrowed heavily from the following:
* [Zach Holman](https://github.com/holman/dotfiles) - I borrow his topical organization scheme
* [Mathias Bynens](https://github.com/mathiasbynens/dotfiles) - mainly for his legendary .macos script
* [Felipe Santos](https://github.com/felipecrs/dotfiles) - chezmoi inspiration
* [Mike Kasberg](https://github.com/mkasberg/dotfiles) - chezmoi inspiration
* [Tom Payne](https://github.com/twpayne/dotfiles) - chezmoi inspiration

### Touch ID reminders on a personal Mac

Run `swift scripts/touch-id-alert.swift --probe` from the dotfiles source directory.
Check that a signing prompt and an SSH approval both produce a Ping, repeat after
15 seconds, and return to idle on dismissal. Press Ctrl-C to stop the probe.
The detector uses [window metadata](docs/adr/0001-touch-id-alerts.md) and can
miss prompts after macOS or 1Password updates. It needs Swift Command Line Tools.

After verifying both prompts, enable the LaunchAgent with `work: false` in
your chezmoi config by running these commands.

```sh
touch ~/.config/chezmoi/touch-id-alert.enabled
chezmoi apply
```

To disable it, remove the marker and run `chezmoi apply` again.
Generic errors appear in Console under `com.jfmercer.touch-id-alert`.
