# AGENTS.md

This file provides guidance for coding agents working in this repository.

## What this is

A [chezmoi](https://github.com/twpayne/chezmoi)-managed dotfiles repository. The source directory lives at `~/.local/share/chezmoi`; chezmoi applies it to `$HOME`.

## Key commands

```bash
chezmoi apply          # apply changes from source to home directory
chezmoi diff           # preview what apply would change (uses delta)
chezmoi status         # show what's out of sync between source and $HOME
chezmoi add <file>     # track a new file from $HOME into this repo
chezmoi re-add <file>  # pull changes made directly in $HOME back into source
chezmoi edit <file>    # edit a tracked file in the source directory
chezmoi cd             # cd into the source directory
```

Apply to a fresh machine (one-liner):
```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/jfmercer/dotfiles/master/scripts/install_dotfiles.sh)"
```

## Working with changes

Edits to tracked files only take effect in `$HOME` after `chezmoi apply` runs — the source directory and `$HOME` can diverge. Before testing a change (e.g. running a tool to see if a config edit worked) or claiming a change is in effect, check whether `chezmoi apply` has been run since the edit (e.g. `chezmoi status` or diff the source file against its `$HOME` target). If it hasn't, remind the user it needs to be run — either to make the change live, or before you can test it yourself.

## Architecture

### File naming conventions (chezmoi)
- `dot_foo` → `.foo` in `$HOME`
- `dot_config/bar` → `~/.config/bar`
- `*.tmpl` → processed as Go templates before applying
- `empty_*` → creates an empty file
- `.chezmoiscripts/` → scripts run by chezmoi at specific lifecycle points

### Template data (`.chezmoi.yaml.tmpl`)
Prompts for `email`, `install_mac_apps`, `install_linux_apps`, `set_git_to_ssh`, and `work` at init time. These are available in templates as `.email`, `.install_mac_apps`, etc. In CI they default to `true`, except `work`, which defaults to `false`. Reference `work` defensively as `get . "work"` so it stays safe on machines whose generated config (`~/.config/chezmoi/chezmoi.yaml`) predates the key — chezmoi reads that generated file, not the `.tmpl`, until `chezmoi init` is re-run.

**Comment with `{{/* … */}}`, never with a bare `#`.** A `#` comment in this file is emitted verbatim into the rendered YAML, and the surrounding whitespace-stripping delimiters swallow its trailing newline — which silently commented out `verbose: true` for a long time. Verify any edit with `chezmoi execute-template --init < .chezmoi.yaml.tmpl`.

Because this file is rendered into `~/.config/chezmoi/chezmoi.yaml` at `chezmoi init` time, editing the template alone changes nothing on an existing machine. Re-run `chezmoi init` (or edit the generated file) to pick up new keys or changed defaults.

**Work machines.** `work: true` makes `dot_gitconfig.tmpl` include an untracked `~/.gitconfig.work`. Employer-specific values (internal hostnames, URL rewrites) belong in that file, never in this repo — it is public. `~/.gitconfig.work` must be recreated by hand on each work machine; git silently ignores the include when it is absent, so a missing file degrades to "no rewrite" rather than an error.

**Commit signing (personal Macs only).** `dot_gitconfig.tmpl` signs commits through 1Password's `op-ssh-sign` under `darwin && !work`, and points `gpg.ssh.allowedSignersFile` at `~/.config/git/allowed_signers` (`dot_config/git/allowed_signers.tmpl`) so `git log --show-signature` can verify. `.chezmoiignore` skips that file under the exact negation of the guard; `templates.bats` asserts the two agree. The public key lives once, as `signing_key` in `.chezmoidata.yaml` — static data chezmoi reads on every apply, no `chezmoi init` needed — because a rotation that updated only one of its two uses would leave commits signed but reported as untrusted.

### Script lifecycle
Scripts in `.chezmoiscripts/` root run on all platforms; those in `darwin/` or `linux/` subdirs run only on that platform.
- `.chezmoiscripts/darwin/run_onchange_before_10_homebrew.sh.tmpl` — installs Homebrew packages/casks (macOS only). Puts `brew` on `PATH` itself via a prefix-detection loop: `chezmoi apply` is not an interactive zsh, so it does not inherit what `homebrew/path.zsh` sets, and on Apple Silicon `/opt/homebrew/bin` is not on the default `PATH`. It also exports `HOMEBREW_CASK_OPTS` (mirroring `homebrew/exports.zsh`) so apply-time cask installs get `--appdir=~/Applications` and `--require-sha`. Casks that upstream ships as `sha256 :no_check` cannot satisfy `--require-sha`, so they live in a separate `$casks_no_sha` list installed in a second pass with that flag dropped — keep that list as short as possible. It runs `brew update` before `brew bundle`, because bundle never refreshes the index: a package added to Homebrew after the local index was last fetched is reported as nonexistent. That is what failed CI's macOS `apply`/`bootstrap` for `herdr-app`, whose cask postdated the runner image.
- `.chezmoiscripts/linux/` — parallel installs for Linux (apt-based, arm64)
- `.chezmoiscripts/darwin/run_after_20_zed_symlink.sh.tmpl` — symlinks Zed's CLI into `~/.local/bin/zed` (every apply, macOS only)
- `.chezmoiscripts/darwin/run_after_25_tailscale_cli.sh.tmpl` — puts Tailscale.app's CLI on `PATH` as `~/.local/bin/tailscale` via a small `exec` wrapper (not a symlink — the standalone Tailscale binary resolves its `.app` bundle from its launch path and panics through a symlink) (every apply, macOS only; no-op when Tailscale isn't installed)
- `.chezmoiscripts/darwin/run_onchange_after_30_bupdate_agent.sh.tmpl` — loads the `Library/LaunchAgents/com.jfmercer.bupdate.plist.tmpl` LaunchAgent, which runs `bin/bupdate-scheduled` hourly. That wrapper runs `bin/bupdate` and writes the log itself (`~/Library/Logs/bupdate.log`), trimming it on each run to the last 3 days (`BUPDATE_LOG_DAYS`). brew prints no timestamps, so each run starts with a `=== bupdate run <epoch> … ===` header and whole runs are dropped by header age. The log is not launchd's `StandardOutPath`, so nothing holds it open while it is rewritten; launchd's own output goes to `bupdate-agent.log`, which only the wrapper's own failures reach. It embeds a hash of the plist so it re-runs (bootout + bootstrap) when the plist changes, since launchd keeps the copy it read at load time. When there is no `gui/<uid>` launchd domain (ssh-only session, some CI runners) it skips the load instead of failing. The plist sets `PATH` and `HOMEBREW_CASK_OPTS` itself because launchd provides none of the shell environment. `Library/` is in `.chezmoiignore` on non-darwin.
- `.chezmoiscripts/run_after_30_asdf_completions.sh` — generates asdf zsh completions into `~/.asdf/completions` (every apply)
- `.chezmoiscripts/run_after_40_op_completions.sh` — generates 1Password CLI (`op`) zsh completions into `~/.cache/zsh/completions/_op`, only when `op` is installed (every apply; no-op otherwise, and `op` is not installed by this repo)
- `.chezmoiscripts/run_onchange_after_100_vim.sh.tmpl` — vim plugin setup. **It feeds vim a FIFO on fd 9 rather than inheriting stdin, and that is load-bearing.** `vim -es` reads Ex commands from stdin, and vim-plug's `--sync` wait loop (`while … sleep 100m`) polls it between clones; an stdin at EOF ends the Ex session mid-install, killing the in-flight git jobs, skipping the remaining `-c` commands and exiting **0**. That is the stdin chezmoi supplies whenever it is not attached to a terminal — CI and the `curl | bash` bootstrap — so this installed nothing there while `set -e` reported success, and worked by hand only because an interactive apply inherits the tty. The `E31: No such mapping` the old comment blamed is a red herring: `s:prepare` does `silent! unmap <buffer> <cr>`, which sets `v:errmsg` without raising. Because vim exits 0 either way, the script then re-asks a fresh vim which entries of `g:plugs` have no directory and fails loudly on any that are missing — do not drop that second invocation for being redundant, it is the only thing that can observe the failure.
- `.chezmoiscripts/run_once_after_110_fix_git_upstream.sh.tmpl` — switches remote from HTTPS to SSH (runs once)

### External dependencies (`.chezmoiexternal.yaml`)
Chezmoi fetches these automatically (weekly refresh): vim-plug, zsh plugins (pure, autosuggestions, completions, history-substring-search, syntax-highlighting, zsh-z), and tmux plugins (tpm, resurrect, continuum, open, copycat, yank, themepack). They land in `~/.vim/`, `~/.local/zsh-plugins/`, and `~/.tmux/plugins/`.

**Every entry is pinned to an exact commit and checksummed with `checksum.sha256`.** These files are sourced into every interactive shell and tmux session, so tracking `master` unverified meant anyone able to push to any one of those repos got automatic code execution here within the refresh period. Do not "simplify" an entry back to `master.tar.gz`.

Pinned to **commits, not tags**: several of these projects stopped tagging years ago while `master` kept moving (tmux-yank's newest release is from 2018, five years behind its master), so "latest tag" silently *downgrades*. A commit SHA is content-addressed, which is at least as strong as a tag — tags can be force-moved, commits cannot.

If *several* entries fail a checksum at once with unchanged refs, suspect GitHub regenerating its auto-archives (it has happened once, in 2023) rather than a compromise — verify, then recompute.

### Bumping pinned dependencies — `bin/bump-deps`

Pins are spread across four files and Dependabot reads none of them. `bin/bump-deps` (Python 3, stdlib only, uses `gh` for the API) walks all of them:

```bash
bump-deps            # status table: class, current, latest
bump-deps --check    # terse; exit 1 if action needed (what CI runs)
bump-deps --apply    # bump versions; confirm each external individually
bump-deps --apply -y   # ... unattended; skip the per-external prompt
                       # (-y, --yes, --externals-all are one flag, not three)
bump-deps --self-test  # prove the in-place editing is surgical
```

**A pin is not always a version.** The tool treats five classes differently, and conflating them would be harmful:

| Class | Where | Bumping means |
|-------|-------|---------------|
| `VERSION` | `install.sh`, `ci.yaml`, `deps.yaml`, linux installs | Latest stable release. Automatic. A pin may carry `hashes` — checksums whose URL embeds the version, so they are *derived*, not independent. Those are recomputed and rewritten in the same operation as the version, for the reason `ACTION` relocks in the same run as it retags. `delta`, `navi` and `tree-sitter` carry them today, because none of them publishes a checksum file for its release binaries. A pin may also carry `latest_url` for an upstream that publishes no GitHub Releases. |
| `ACTION` | `ci.yaml`, `deps.yaml`, `actions.lock` | A GitHub Action referenced by an exact `vX.Y.Z` tag and locked to a commit by `.github/workflows/actions.lock`. Rewrites the tag in every workflow, then regenerates the lockfile with `gh actions-lock --no-onboard` in the same run. Automatic, but needs the `gh-actions-lock` extension; without it `--apply` aborts rather than leave tags the lockfile does not cover. |
| `EXTERNAL` | `.chezmoiexternal.yaml` (14) | Move to master HEAD, recompute checksum. Confirmed per entry, because it pulls upstream code nobody has read — `-y` (aka `--yes`, `--externals-all`) waives that prompt for the whole run. |
| `CONTENT` | *(registry empty)* | A hash over an *unversioned* URL. A change means upstream rewrote the file — a trust decision, so it is reported and needs `--accept <name>`. `rustup` was the only member; it moved to `VERSION` and has since been dropped entirely (see below). The class is kept because the shape recurs and is currently *unpinned* in two places: `install.sh` curls `get.chezmoi.io`, and the Homebrew bootstrap curls a `HEAD` URL. |
| `ANCHOR` | `EZA_KEY_FPR`, `CHARM_KEY_FPR` | A GPG public-key fingerprint. **Never rewritten automatically.** A mismatch is key rotation or an attack; verify against upstream's own announcement and edit by hand. `CHARM_KEY_FPR` (Charm's apt repo, for glow) carries an expiry of 2027-07-13, so it *will* rotate on schedule — unlike eza's. |

It also asserts cross-file invariants, notably that **`.chezmoiversion` must not exceed `install.sh`'s `CHEZMOI_VERSION`** — the floor is the minimum chezmoi allowed to read this source, so if it outruns the version the bootstrap installs, a fresh machine installs chezmoi and is then refused by it. It further rejects externals tracking a moving ref, and — walking every `uses:` in every workflow, not just the registered ones — any action that is not a registered `ACTION` pin, not on an exact `vX.Y.Z` tag, or not listed for that workflow in `actions.lock`. That last check is the offline half of `gh actions-lock --verify` (coverage, not trust), so `--check` catches a forgotten relock without the extension installed. It also requires the two `gh-actions-lock` VERSION pins (`ci.yaml` verifies, `deps.yaml` writes) to agree.

It likewise requires that **every `*_SHA256*` in the linux installs script is registered as a `hashes` entry, and vice versa** — the same check as the fingerprint one below, in both directions, because these are derived values that never fail noisily on their own. An unregistered checksum is simply never recomputed, so the next bump moves `DELTA_VERSION` and leaves it describing the *previous* release: a tree that reports `current` and cannot install. A registered one with no counterpart in the script makes `--apply` abort after the version line has already been rewritten, leaving the tree half-bumped.

It also requires that **every `*_KEY_FPR` in the linux installs script is registered in `ANCHOR_PINS`**. The fingerprint in the script only blocks a bad key at install time; it is the `ANCHOR_PINS` entry that makes `deps.yaml` fetch the live key weekly and report a rotation. Those live in two files, so before this check an unregistered pin was simply never watched — while the report went on listing every anchor it *did* know as `current`. Precisely the `deps.yaml` failure below, one pin class over: a staleness detector certifying something it had never read.

#### Linux installs no Rust toolchain — delta, navi and tree-sitter are prebuilt binaries

On Linux, `git-delta` and `navi` used to be built with `cargo install`, and `tree-sitter-cli` was installed through a `cargo-binstall` that was itself compiled from source. That made rustup a hard dependency and put hundreds of crate downloads and several minutes of compilation into every fresh install. All three are now fetched from their own GitHub releases, the way lazygit is, and rustup is not installed at all. (macOS gets all three from Homebrew, unchanged.)

- **The checksums are ours, not upstream's.** None of the three publishes a checksum file, so each is a `VERSION` pin with two derived `hashes` (x86_64, aarch64) that `bump-deps` computes from the bytes it downloads. That is a trust-on-first-use pin: it guarantees every machine gets the *same* binary as when the pin was set, not that the binary is what the maintainer built.
- **`cargo-binstall` was considered and rejected.** It would have pulled delta and both-arch navi on x86_64 from **QuickInstall**, a third-party build service, rather than from upstream — delta's crate is `git-delta` but its assets are named `delta-…`, which binstall's heuristics miss — and it verifies nothing beyond TLS for upstream assets.
- **navi on x86_64 is the musl build**, because navi publishes no x86_64 glibc one. It is static, so that is harmless.
- **tree-sitter's binaries need glibc ≥ 2.39** (delta's need 2.34). Fine on Kali, Debian trixie and Ubuntu 24.04; not on bookworm or 22.04 — which LazyVim's Neovim floor already rules out on those.
- **The `getconf LONG_BIT` check is kept from the rustup era.** `uname -m` cannot see a 64-bit kernel running a 32-bit userland, and only 64-bit builds are pinned, so the script refuses rather than dying later with a bare `Exec format error`.

`rust/path.zsh` still adds `~/.cargo/bin` to `PATH`; with no `~/.cargo` that is a no-op, and it keeps working if you install a toolchain by hand.

**If rustup is ever needed again, do not use `curl https://sh.rustup.rs | sh`.** That script lives at an unversioned URL that changes every release (so a hash pin over it breaks CI on upstream's schedule), and it performs no integrity check on the `rustup-init` binary it then fetches from the floating `dist/` path. What this repo did instead, and what git history still has: fetch `rustup-init` from the immutable `static.rust-lang.org/rustup/archive/<version>/<target>/rustup-init`, verify it against a pinned hash, read the stable version from `release-stable.toml` (rust-lang/rustup cuts no GitHub Releases — that is what `bump-deps`' `latest_url` exists for), and save it under its **real basename**: `rustup-init` is a multi-call binary that dispatches on `argv[0]`, so from a bare `mktemp` path it exits with `unknown proxy name: 'tmp'`.

#### The weekly job — `.github/workflows/deps.yaml`

It runs `--check` every Monday and then **splits the report by pin class**, because the classes are not interchangeable:

| What `--check` reported | Where it goes |
|---|---|
| `stale:` / `behind:` — the `VERSION`, `ACTION` and `EXTERNAL` classes | `--apply -y` on the `deps/bump-pins` branch, pushed as a **pull request**. These rewrites are mechanical, so the diff is the review. |
| `ROTATED:` / `CHANGED:` / `unverifiable:` / `invariant:` | The single tracking issue, as before. `bump-deps` deliberately refuses to rewrite a GPG fingerprint or an unversioned installer's hash, so a PR for one would be an empty diff — and routing them down the PR path would silently drop the alert. |

Both can fire in the same run; they are independent. The issue step is deliberately ordered **before** the bump, so a `--apply` that dies cannot swallow a key rotation on its way out. And `--check` exiting anything other than 0 or 1 fails the job on the spot: that is `bump-deps` failing to *look*, not a report about pins, and every step below is gated on an output such a run never produced — so the job would otherwise go green having opened nothing, and then close last week's issue on the strength of a report that does not exist.

It opens a PR; it never merges one, and it never pushes to master. One long-lived branch and one PR, mirroring the single tracking issue — force-pushed from that week's master, because a job that opens a fresh PR every Monday builds a queue nobody reads.

`tests/python/test_bump_deps.py` reads the real workflow and asserts every status `gather()` can emit is matched by exactly one of those two greps. A status in neither would be reported by `--check` — exit 1, job green — and then acted on by nobody, while the close-the-issue step tidied away the previous week's notice on its way past.

**`DEPS_PR_TOKEN` is a fine-grained PAT, and not for want of permissions.** GitHub refuses to fire `pull_request` workflows for anything the `GITHUB_TOKEN` creates, so a PR opened with it arrives with **no checks at all** — and on a bump that is the entire review: CI is what verifies a new external checksum against what upstream now serves (the `apply` job) and what verifies the regenerated `actions.lock` (the `workflows` job). The token needs three permissions on this repository and no more:

| Permission | For |
|---|---|
| Contents: write | pushing the branch |
| Pull requests: write | opening, editing and labelling the PR |
| **Workflows: write** | `bump-deps` rewrites the `ACTION` tags and `actions.lock`, all *inside* `.github/workflows/`, and GitHub rejects a push touching a workflow file from a token without this — with an error about scopes that names neither the workflow nor the offending file |

The `GITHUB_TOKEN` keeps `contents: read` + `issues: write` and nothing more; it never gains write on the repository's code. Fine-grained PATs expire, so a red job here is as likely to be an expired token as a real failure — check that first. If the secret is missing entirely the job fails loudly with an `::error::` saying exactly what to create, rather than degrading to something quieter.

The push authenticates through a `credential.helper` that echoes `$DEPS_PR_TOKEN` out of the step's environment. That keeps `persist-credentials: false` on the checkout meaningful (no token in `.git/config`) and keeps the token off a command line, where anything else on the runner could read it out of `argv`.

chezmoi is deliberately **not** installed in this job. `bump-deps`' own external verification shells out to `chezmoi apply --dry-run --refresh-externals`, which resolves its source directory from `~/.local/share/chezmoi` rather than the checkout — so it would verify the wrong tree. Absent, it prints "skipping" and returns success; the real check is CI's `apply` job on the PR.

#### Actions are locked by `actions.lock`, not by inline SHAs

`uses:` lines carry a readable exact tag (`actions/checkout@v7.0.1`); **what runs is the commit in `.github/workflows/actions.lock`**, a [GitHub Actions workflow lockfile](https://docs.github.com/actions/concepts/security/workflow-dependency-lockfiles) generated by the `gh actions-lock` CLI extension (`gh extension install github/gh-actions-lock`). It records, per dependency, the commit plus the numeric `owner_id`/`repo_id`, and the runner refuses a run whose tag has moved, whose commit is no longer reachable from that tag, or whose repository is not the one locked. That is the guarantee the previous inline `@<sha> # vX.Y.Z` pins gave — a force-pushed tag cannot change what runs — and it covers transitive dependencies of composite actions, which inline pins never did.

**Never edit `actions.lock` by hand, and never commit a `uses:` change without it.** After adding, removing or retagging any `uses:` (or adding a workflow that has one), run `gh actions-lock` from the repo root and commit both together. Three things catch a forgotten relock: `bump-deps --check` (offline coverage), the `workflows` job's `gh actions-lock --verify` step (full check, online), and zizmor, which reports every tag-pinned `uses:` as `unpinned-uses` when no lockfile covers it.

Things that look like simplifications and are not:

- **Do not go back to inline SHAs "for zizmor".** `gh actions-lock` rewrites them to tags anyway, and zizmor ≥ v1.32.0 reads the lockfile. The trade is real, though: zizmor's `impostor-commit`, `ref-version-mismatch` and `stale-action-refs` audits inspect the `uses:` line and have nothing to check on a tag; the lockfile's repo-ID and reachability checks now do that job. zizmor's lockfile support is documented as **experimental**.
- **`--no-onboard` in `relock()` is deliberate.** Automation may only re-pin workflows already in the lockfile. Onboarding a new workflow is a human running `gh actions-lock`. Never add `--accept-moved` to anything unattended — GitHub's docs say so explicitly; it would silently accept a rewritten tag.
- **Reusable workflows (`jobs.<id>.uses`) are not covered by the lockfile.** None exist here today; if one is ever added it needs a full commit SHA, and `bump-deps`' invariant will reject it as not being an exact tag — handle that case deliberately rather than loosening the check.
- **The "Require lockfile" policy** (Settings → Actions → Policies) is what makes GitHub *block* a workflow that is not onboarded, rather than run it on bare tags. It is a repository setting, not something in this tree, so it must be enabled by hand; without it, a PR that deleted `actions.lock` would still fail CI (the three checks above), but the workflows in that PR would run unlocked while doing so.
- **`tests/fixtures/zizmor/canary.yml` stays hash-pinned.** It is not a real workflow; its wrong version comment is what proves zizmor's online audits ran, which still matters for `known-vulnerable-actions`. It lives outside `.github/workflows/` and so is outside the lockfile's scope.

`actions/checkout` is used in **both** workflows, which is why an `ACTION` pin holds a list of files. Before this class did, only `ci.yaml` was registered, so `--apply` would rewrite five pins there, silently leave `deps.yaml` behind, and then report "all pins current" — the staleness detector certifying a file it had never read.

### Zsh loading order (`dot_zshrc`)
1. `*/exports.zsh` files — environment variables
2. `*/path.zsh` files — `$PATH` modifications
3. `zsh/prompt.zsh` — pure prompt
4. Plugins from `~/.local/zsh-plugins/` (order matters: syntax-highlighting before history-substring-search)
5. All remaining `*.zsh` files in topic directories (excluding `path.zsh`, `exports.zsh`, and `prompt.zsh`, already loaded above)
6. `~/.localrc` if present (machine-local secrets, not tracked)

**Pass 5 is alphabetical, and `brew shellenv` must not run in it.** `/opt/homebrew/bin` is in neither `/etc/paths` nor `/etc/paths.d`, so `homebrew/path.zsh` is the only thing that puts Homebrew on `PATH` — which is why it lives in pass 2 and must stay there. It used to be `homebrew/homebrew.zsh`, in pass 5, where every topic dir sorting before `homebrew/` (`asdf`, `atuin`, `fzf`, `git`, `gpg`) ran against a `PATH` that had no Homebrew on it yet. `cached-eval`'s `[[ -x $bin ]]` guard then took its silent `return 0`, so atuin's Ctrl-R and fzf's Ctrl-T/Alt-C were simply never bound — no error, no output, just a dead key.

It only broke shells whose *parent* had no Homebrew on `PATH`, which made it look intermittent: a shell started from another configured shell inherited enough `PATH` to work. herdr panes did not — Ghostty is a GUI launch, and the herdr server hands its own environment to every pane it spawns. So the symptom was "Ctrl-R does nothing in a new herdr tab" and nowhere else. An `invariants.bats` test now asserts `brew shellenv` is invoked from a `*/path.zsh`. Anything new that reaches for a Homebrew-installed binary is subject to the same rule: it either lives in pass 2 or later than `homebrew/` alphabetically.

Completion caches live under `$XDG_CACHE_HOME/zsh/` (`zcompdump`, `zcompcache/`), not in `$HOME`. `compinit` is invoked with an explicit `-d` for that reason; if you change the path, change it in both `dot_zshrc` and `zsh/completion.zsh`.

`TERM` is deliberately **not** set anywhere. Ghostty, tmux (`dot_tmux.conf` sets `tmux-256color`) and herdr each set it correctly; a blanket `export TERM=xterm-256color` used to overwrite all three. If an ssh target lacks a terminfo entry, fix it there (`infocmp -x | ssh host -- tic -x -`) or set `term =` in `dot_config/ghostty/config.tmpl`.

Startup performance: `dot_zshrc` defines a `cached-eval` helper that caches the output of `eval "$(cmd init ...)"` style hooks in `~/.cache/zsh/` and re-runs the command only when the tool's binary is newer than the cache (used by `atuin/atuin.zsh` and `homebrew/path.zsh`). Prefer `cached-eval <cache-name> <cmd> <args...>` over `eval "$(...)"` for new integrations, zsh builtin parameters (`$OSTYPE`, `$HOST`, `$TTY`, `$commands[...]`) over `$(uname)`/`$(tty)`/`$(which ...)` forks, and chezmoi apply-time scripts over per-shell setup work.

Completions: tool completions generated at apply time land in the shared `~/.cache/zsh/completions/` dir, which `dot_zshrc` adds to `fpath` before `compinit` (used by the `op` completions script). Drop a `_toolname` file there from a `run_after_*_completions.sh` script and `compinit` picks it up — no per-shell generation and no `fpath` change needed. (asdf is the exception: its completions live in asdf's own `~/.asdf/completions`, added to `fpath` by `asdf/asdf.zsh`.)

### Topical organization
Each tool/concern has its own directory with `.zsh` files:
- `exports.zsh` — env vars
- `path.zsh` — PATH additions
- `alii.zsh` — aliases
- `*.zsh` — everything else

Active topics: `asdf`, `atuin`, `fzf`, `git`, `gpg`, `homebrew`, `kali`, `macos`, `rust`, `system`, `zsh`.

Topic files are sourced on **every** platform — the `*/*.zsh` glob in `dot_zshrc` has no OS filter. Anything platform-specific needs its own guard inside the file (`[[ $OSTYPE == darwin* ]] || return 0` in `macos/alii.zsh`, `$HOST` matching in `kali/path.zsh`).

### `bin/` scripts
Custom executables that run in-place from the chezmoi source directory. `system/path.zsh` adds `$DOTFILES/bin` to `$PATH`, so nothing is copied or symlinked elsewhere. Before adding a new script, check here first:
- `bupdate-scheduled` — the LaunchAgent's entry point for `bupdate`: trims and appends to `~/Library/Logs/bupdate.log`. Has a sourced-guard; tested in `bupdate_scheduled.bats`
- `bupdate` — `brew update && brew upgrade --no-ask "$@" && brew cleanup`; stops at the first failure, extra args go to `brew upgrade`. Runs hourly on macOS via a LaunchAgent; see the `run_onchange_after_30_bupdate_agent` script above
- `bump-deps` — reports and bumps every pinned dependency across the four files that hold them; the only Python script in `bin/`. See "Bumping pinned dependencies" above.
- `git-*` — custom git subcommands: `backup-branch`, `checkout-default-branch`, `clean-submodules`, `copy-branch-name`, `delete-local-merged`, `nuke`, `promote`, `track`, `unpushed`, `unpushed-stat`, `up`

`git-delete-local-merged` is the only one of those with real logic, and it depends on a fact about **this GitHub repo**: `allow_squash_merge` and `allow_merge_commit` are off, so every PR lands as a **rebase merge**. That replays a branch onto `master` under new SHAs, which means the branch tip is never an ancestor of anything and `git branch --merged` — the predicate the script used for years — can never report it. It reported `No merged branches to delete.` on a repo full of merged branches.

So it takes a second route: every commit patch-identical to something upstream (`git cherry`) **and** no remote-tracking branch. Both, deliberately. Patch identity alone keeps a merged branch you are still using; an absent remote alone would delete a branch you abandoned and cleaned up without merging. git considers such branches unmerged, so this path deletes with `git branch -D` — which is why `-n`/`--dry-run` exists, and why naming branches explicitly is supported. If the repo's merge strategy ever changes, revisit the predicate rather than assuming the ancestry check carries it.

The second half of that predicate is **not** `%(upstream:track)` = `[gone]`, though it was at first, and that kept the script inert for the common case. `[gone]` requires a *configured upstream*, which only `git push -u` (or a bare `git push` under `push.autoSetupRemote`) creates. Pushing by name — `git push origin <branch>`, an explicit refspec, which is what `gh pr create` and most muscle memory do — sets none. Such a branch gets merged and its remote copy pruned by `fetch.prune` without git ever writing anything to the local ref, so it read as *"merged upstream, but its remote branch still exists"* and was silently kept forever. It now falls back to asking whether `refs/remotes/*/<branch>` exists at all, which covers both how a branch was pushed.
- `secret` — Keychain CRUD wrapper around macOS `security` (`set`/`get`/`rotate`/`rm` generic-password secrets; account defaults to `$USER`, override with `$SECRET_ACCOUNT`). Also provides the **env bundle** (`env` / `env-edit` / `env-import`) — see below.
- `ghostty-session` — what Ghostty runs as its `initial-command`; launches or attaches herdr, then falls through to a login shell. See "Ghostty starts herdr" below
- `herdr-reload-all` — re-execs the login shell (`reload`) in every herdr *shell* pane at once (agent panes skipped); for applying updated dotfiles across all tabs/workspaces. On a `herdr pane list` protocol mismatch (CLI newer than the running server, common after `brew upgrade herdr`) it prints how to restart the server rather than leaking raw JSON; it never restarts the server itself (that would kill every pane process, agents included)
- `enum`, `makeEnv` — misc utilities (Linux/Kali oriented)
- `start-bloodhound`, `tun0.sh`, `pycharm` — security/tool launchers
- `ps*.ps1` — PowerShell helpers (Base64 encode, reverse shell scaffold)
- `time-startup` — times 10 interactive zsh startups
- `update-discord` — downloads and installs the latest Discord .deb (Linux)

### Repository layout — this is a deliberate two-mode design, not a half-finished migration

The tree mixes chezmoi-native entries with Holman-style topical directories **on purpose**. Do not "finish the migration" by converting one into the other.

**The rule for new config:**
- Does it have to exist as a file in `$HOME` for some other program to read? → chezmoi-native: `dot_foo`, `dot_config/foo/`, `*.tmpl`.
- Is it only ever read by an interactive zsh, or executed by you from `$PATH`? → a topic directory or `bin/`, sourced/executed **in place** out of `$DOTFILES`.

Everything in the second group is listed in `.chezmoiignore` so chezmoi never copies it to `$HOME`. That is load-bearing, not cleanup debt: `dot_zshrc` sources `$DOTFILES/*/*.zsh` directly from the source directory, and `system/path.zsh` puts `$DOTFILES/bin` on `$PATH`. The upside is that editing a topic file or a `bin/` script takes effect in the next shell with no `chezmoi apply`; the tradeoff is that those files are invisible to `chezmoi diff`/`status`, so mistakes in them surface at shell startup rather than at apply time.

**Unmanaged (in `.chezmoiignore`):**
- Topic directories sourced in place: `asdf/`, `atuin/`, `fzf/`, `git/`, `gpg/`, `homebrew/`, `kali/`, `macos/`, `rust/`, `system/`, `zsh/`
- `bin/` — executables put on `$PATH` in place
- `terminal/` — **hand-applied** terminal profiles, see below
- `tests/` — the test suite; see "Tests" below
- `.claude/`, `.github/`, `.vscode/`, `scripts/`, `install.sh`, and the docs

### Hand-applied config — do not judge these by "is anything referencing it?"

Some files here are reference material that a human imports by hand. Nothing in the repo invokes them, so a grep for references finds nothing and they *look* dead. They are not. Before deleting anything on "unreferenced" grounds, check whether it belongs in this category — a repo-wide grep cannot distinguish "dead" from "applied manually".

- `terminal/MATE.terminal` — a **dconf dump** (starts `[global]`), for the MATE/GNOME terminal on Linux desktops:
  ```bash
  dconf load /org/mate/terminal/ < terminal/MATE.terminal
  ```
- `terminal/Monokai.terminal` — an Apple **plist**, a profile for macOS's native Terminal.app. Import via Terminal → Settings → Profiles → Import, or `open terminal/Monokai.terminal`.
- `terminal/Molokai.terminal` — the same kind of plist, but generated from **Ghostty's own `Molokai` theme**, so Terminal.app matches what `dot_config/ghostty/config.tmpl` sets. Despite the near-identical name it is *not* a variant of `Monokai.terminal`: every color differs (background `#121212` vs `#272822`, red `#fa2573` vs `#8a0031`), and it additionally defines `ANSIWhiteColor`/`ANSIBrightWhiteColor`, which `Monokai.terminal` omits. Both are kept — Monokai is the classic scheme, Molokai is the Ghostty-matching one.

All three are live. `MATE.terminal` was previously *also* loaded automatically by the Parrot bootstrap script; retiring Parrot removed that one automated caller but not the file's purpose.

Colors in these plists are `NSKeyedArchiver`-encoded `NSColor` objects (an `NSRGB` component string in device RGB, or `NSWhite` for grays) — **not** hex strings, so they cannot be hand-edited in a text editor. `Molokai.terminal`'s values were derived from Ghostty's own theme file (`Ghostty.app/Contents/Resources/ghostty/themes/Molokai`); re-derive them from that source rather than trying to patch a value in place. No script in this repo does that — it was a one-off, and deliberately not added to `bin/`, since these files change approximately never.

A profile's own colors are unaffected by the terminal's color depth — Terminal.app draws them from its settings at full 8-bit-per-channel fidelity, and always did. Color depth only ever governed what SGR sequences *applications* could express. As of Terminal.app 2.15 (macOS 26 Tahoe) that limit is gone too: it supports 24-bit color and sets `COLORTERM=truecolor`. Note it still reports `TERM=xterm-256color`, whose terminfo entry advertises no `Tc`/`RGB`, so apps sniffing terminfo instead of `COLORTERM` will still fall back to 256 colors. Do not "fix" that by setting `TERM` — see the `dot_zshrc` note above on why `TERM` is deliberately unset here.

`invariants.bats` asserts that whatever theme `dot_config/ghostty/config.tmpl` sets has a same-named profile in `terminal/`, with a matching `name` key (Terminal.app lists profiles by that key, not by filename). It is an **existence** check that never enumerates `terminal/`, so a theme change asks you to *add* a profile and can never implicate the ones already there. Do not "tighten" it into a check that every profile corresponds to a live theme — that would contradict this section's whole premise.

Note: `dot_config/zed/settings.json` (managed by chezmoi) is Zed's editor config, applied to `~/.config/zed/settings.json`; the Zed CLI symlink is handled by `.chezmoiscripts/darwin/run_after_20_zed_symlink.sh.tmpl`. `dot_config/ghostty/config.tmpl` (managed by chezmoi) is Ghostty's terminal config, applied to `~/.config/ghostty/config`. `dot_config/herdr/config.toml` (managed by chezmoi) is herdr's config, applied to `~/.config/herdr/config.toml`. `dot_config/glow/glow.yml` (managed by chezmoi) is glow's config, applied to `~/.config/glow/glow.yml`. `dot_config/herdr-app/keys.json` and `dot_config/herdr-app/themes/catppuccin.json` (managed by chezmoi) are the Herdr desktop app's (`herdr-app` cask) keybinds and theme, applied to `~/.config/herdr-app/`; the app has no prefix keys, so the tmux-aligned `ctrl-a` binds in `dot_config/herdr/config.toml` became `cmd-|`, `cmd-_` and `ctrl-cmd-h/j/k/l`. `keys.json` is the full key table, not an overlay, so default keys added by later app versions will not appear in it. `settings.json` there is deliberately untracked: the app rewrites it (zoom keys), so selecting the theme with `"theme": "catppuccin"` must be done by hand per machine. `dot_config/nvim/` (managed by chezmoi) is Neovim's config, applied to `~/.config/nvim/` — see below. `dot_config/rex/` (managed by chezmoi) is the Rex terminal's config, applied to `~/.config/rex/`; only that directory is tracked. Rex's interface, theme and terminal settings live in `~/Library/Preferences/com.superlogical.rex.plist` (the app's Settings window, not `init.lua`, whose Lua API cannot set them) and are deliberately untracked — that plist mixes them with per-machine state (window frames, session IDs, server routes). The server reads `init.lua` only on `rex config reload` (or `ctrl-a r`), not on file change, so run that after `chezmoi apply`.

### Neovim / LazyVim (`dot_config/nvim/`) — the default editor, but separate from vim

`dot_config/nvim/` is the [LazyVim](https://www.lazyvim.org/) starter, copied in from `LazyVim/starter` at commit `803bc181d7c0d6d5eeba9274d9be49b287294d99`, verbatim apart from one line. `LICENSE`, `README.md` and the starter's `.gitignore` were left behind: the first two are repo boilerplate rather than config, and the third only means anything if `~/.config/nvim` is itself a git repo, which it is not.

**Nothing here is shared with vim, and no vim settings were ported.** `dot_vimrc`, the `.vim/autoload/plug.vim` external and `run_onchange_after_100_vim.sh.tmpl` are untouched, and vim stays in both install lists. The two editors need no guard to stay apart: Neovim does not read `~/.vimrc` and `~/.vim` is not on its `runtimepath` (verified both directions). There is no `nvim` alias because none is needed — `nvim` is the binary's own name.

**nvim is now what every editor hook points at**, which was not true when this config landed — it was introduced deliberately dormant, reachable only by typing `nvim`. The five places that named vim and now name nvim: `VISUAL`/`EDITOR` in `dot_zshenv`, `core.editor` in `dot_gitconfig.tmpl`, `v`/`ev` in `system/alii.zsh`, `egc`/`egi` in `git/git-alii.zsh`, and the `${EDITOR:-…}` fallback in `bin/secret`. vim is still installed and still fully configured, so `vim` at a prompt behaves exactly as it always did; nothing *defaults* to it any more. `invariants.bats` asserts that no editor hook has drifted back — the failure it guards against is silent, since a stale `vim` works fine and simply gives you the wrong editor.

`ev` changed target as well as editor: it was `vim ~/.vimrc`, it is now `nvim ~/.config/nvim`, because nvim never reads `~/.vimrc`. That is the *applied* config, so edits there drift from the chezmoi source — `erc` (Zed on `$DOTFILES`) is the tracked route. `~/.vimrc` has no alias any more; type `vim ~/.vimrc`.

`~/.config/nvim` previously held an **NvChad** starter clone, installed 31 Jul 2026 and never customized (clean tree against upstream, zero local commits). It was removed to make room for this, so it is not a mystery to rediscover. Note the ordering that mattered: the old config had to go *before* `chezmoi apply`, because apply merges into an existing directory and would otherwise have left NvChad's `lua/chadrc.lua` and `lua/options.lua` sitting beside LazyVim's files — a hybrid that starts and misbehaves instead of failing cleanly.

One local change, asserted by `invariants.bats` because re-syncing that file from upstream drops it **silently** — `jk` simply starts typing a literal `jk`:

| Change | File | Why there |
|---|---|---|
| `vim.keymap.set("i", "jk", "<Esc>", …)` | `lua/config/keymaps.lua` | LazyVim's docs are explicit that `LazyVim.safe_keymap_set` is internal and must not be used in your own config. Costs a `timeoutlen` wait on a literal `jk` typed in insert mode. |

**The leader is `<Space>`, and nothing here sets it** — that is LazyVim's own default (`lazyvim/config/options.lua:2`), so `lua/config/options.lua` is byte-identical to the starter and carries no local lines at all. It used to set `,`, which shadowed vim's built-in `,` (repeat last `f`/`t` backwards); that was changed on 2026-09-01, and the explicit assignment was dropped rather than left restating upstream. `<Space>` shadows only the one-char-right motion, which `l` already does. `invariants.bats` no longer checks `options.lua`, because there is nothing there that upstream could revert.

If you ever need a leader *other* than `<Space>`, `lua/config/options.lua` is still the right place — the ordering is what makes it work. LazyVim's `M.load()` (`lua/lazyvim/config/init.lua:295`, comment: *"always load lazyvim, then user file"*) sources `lazyvim.config.options` and *then* the user's `config.options`, so a value set there wins; and that same `M.load("options")` runs before lazy.nvim sources any plugin spec, which is the condition mapleader has to meet, since plugins resolve `<leader>` in their `keys` at map time. Re-add the invariant if you do, since the failure is silent.

Note vim's *own* leader in `dot_vimrc:169` is still `,`, and README's `,ev`/`,sv` are vim's mappings — the two editors are unrelated here. `maplocalleader` is left at LazyVim's `\`.

**`lua/plugins/example.lua` must stay**, even though every line in it is commented out: `lua/config/lazy.lua` does `{ import = "plugins" }`, and an empty `lua/plugins/` makes lazy.nvim complain on every startup.

**`lazy-lock.json` is deliberately not tracked.** lazy.nvim rewrites it on every `:Lazy update`, so a tracked copy would put `chezmoi status` permanently out of sync. `.chezmoiignore` carries an entry for it, but that entry is belt-and-braces — it is the only line in that file naming a *target* path rather than a source-dir one, and chezmoi does not document whether `chezmoi add` honours the file at all. What actually keeps the lockfile untracked is that it is never added, which is what `invariants.bats` asserts. The tradeoff accepted here: plugin versions are not reproducible across machines.

`neovim` is in the `$brews` list and in the linux installs `packages=()`. Kali is fine (it tracks Debian testing/unstable, currently 0.12.x, above LazyVim's 0.11.2 floor); Debian *stable* is not (trixie ships 0.10.4, bookworm 0.7.2), where nvim installs but LazyVim refuses to start with a version error.

**Why glow's config lives under `dot_config/` even on macOS.** glow searches `$GLOW_CONFIG_HOME`, then `$XDG_CONFIG_HOME/glow`, then the platform config dir — which on macOS is `~/Library/Preferences/glow`, *not* `~/.config`. Because `dot_zshenv` exports `XDG_CONFIG_HOME`, the XDG path wins on both platforms and one tracked file covers both; without that export macOS would need a second, `Library/`-shaped copy. Its `pager: true` is what makes bare `glow foo.md` page — glow reads the key into the same variable `--pager` sets (`pager = viper.GetBool("pager")`), so it is equivalent to the flag, not a weaker default. Note glow does **not** gate paging on stdout being a TTY, so this applies to piped runs too; `less` passes through when stdout is not a terminal, so that is harmless.

**`width: 0` is load-bearing, and it does not mean "no wrapping".** glamour never reflows a paragraph — a soft line break in the source survives verbatim into the output, and `width` only re-wraps *individual source lines* that exceed it. So a width narrower than the file's own hard wrap does not re-fill the paragraph; it sheds the last word or two of every line onto a line of its own, giving a ragged column of one-word lines. This was `width: 100` — exactly what most Markdown is hard-wrapped at, and glamour's margins cost 4 columns, leaving 96 usable, so every line overflowed by a word. `0` reaches glow's detection branch (`main.go`: `if !cmd.Flags().Changed("width")` → terminal width, capped at 120, else 80 when stdout is not a TTY), which is wider than a 100-column source and still fits tables to the terminal. Passing `-w 0` on the *command line* is a different thing entirely: the flag counts as changed, wrapping is genuinely disabled, and a wide table runs straight past the terminal edge.

**`width: 0` narrows that problem without removing it.** The render field is `width - 4` and detection is capped at **120**, so a file hard-wrapped at 103 still stubs on a 104-column terminal, and one wrapped past ~116 stubs at any terminal size. glow has no reflow option — `--preserve-new-lines` does not affect softbreaks in either direction, verified against 3.0.0. The only durable fix is upstream of the renderer: do not hard-wrap paragraphs when writing Markdown in the first place.

### Secrets and shell startup: the `secret` env bundle

`~/.localrc` (untracked, machine-local) is where API tokens get exported. The
obvious way to write it is one Keychain lookup per variable:

```zsh
export SNYK_TOKEN=$(secret get snyk_api_key)     # ~48 ms, every shell
```

**Each of those costs a full Keychain round trip — measured at ~48 ms.** Ten of
them is ~480 ms added to *every* interactive shell, which was ~78% of total
startup. `zprof` does not reveal this: the cost is forks from a sourced file,
not time in shell functions.

Use the bundle instead. Every value still lives only in the Keychain, but in a
single item, so the shell pays one read:

```zsh
eval "$(secret env)"                              # in ~/.localrc
```

Measured over 10 variables: **~590 ms → ~90 ms.**

Managing it:

```bash
secret env-edit                                          # edit in $EDITOR
printf 'SNYK_TOKEN=snyk_api_key\n' | secret env-import   # build from existing items
secret env                                               # print it (what eval consumes)
```

The item is `$SECRET_ENV_NAME` (default `shell_env`), holding base64 of a block
of `export VAR='value'` lines — base64 because `security add-generic-password`
takes the value as an argument rather than on stdin. Values touch disk only as
a mode-0600 temp file during `env-edit`, removed on exit.

Two rules for `~/.localrc`, since it runs on every interactive shell:

- Never put a literal secret in it. Sensitive values belong in the Keychain and
  come back through the bundle.
- Watch per-line forks generally, not just Keychain reads. Three eager
  `ssh-add --apple-use-keychain` calls used to cost ~47 ms there. They are gone:
  `~/.ssh/config` has `AddKeysToAgent yes` + `UseKeychain yes` under `Host *`
  plus a per-host `IdentityFile`, so keys load on first use instead.

**SSH host-pattern gotcha, learned the hard way.** `Host *.github.com` does
**not** match `github.com` — the `*.` requires a subdomain. That config looked
correct for years while doing nothing; GitHub SSH only worked because the eager
`ssh-add` had pushed the key into the agent. Removing those lines without
fixing the pattern would have broken push access. `gitlab.com` had no
`IdentityFile` at all, hidden the same way — that key has since been retired and
its config block commented out, so don't go looking for it. Always verify with:

```bash
ssh -G github.com | grep -E '^identityfile'   # must list the intended key
SSH_AUTH_SOCK=/dev/null ssh -T git@github.com # proves it works without the agent
```

The `SSH_AUTH_SOCK=/dev/null` form is the important one: it bypasses the agent,
so it tests what a brand-new shell actually gets rather than what a
long-running agent happens to be holding.

### tmux / herdr alignment
`dot_tmux.conf` and `dot_config/herdr/config.toml` are intentionally kept aligned (same Ctrl-a prefix, `|`/`-` split keys, vi copy mode, session-persistence behavior). When changing a setting in one, mirror the equivalent setting in the other — the tmux↔herdr mapping lives as comments in `dot_config/herdr/config.toml`.

### Ghostty starts herdr

`dot_config/ghostty/config.tmpl` sets `initial-command` to `bin/ghostty-session`, so opening Ghostty lands you in herdr. **The launch-or-attach decision is herdr's, not ours** — bare `herdr` starts the headless server if it is not running and attaches to the existing session if it is. Nothing here inspects `herdr status`; don't add a check that duplicates it.

The wrapper exists for the three things herdr cannot do when the *GUI* starts it:

- **It finds the binary.** A GUI launch inherits none of the `PATH` that `homebrew/path.zsh` and `system/path.zsh` build — `PATH=/usr/bin:/bin sh -c 'command -v herdr'` fails, so `initial-command = herdr` would not resolve. `find_herdr` falls back to a prefix loop, the same problem and fix as in `run_onchange_before_10_homebrew.sh.tmpl`. `herdr_candidates` is a *function* so tests can redirect it; a constant would make the "herdr is not installed" test attach to a live session on a developer machine.
- **It cannot lock you out.** Ghostty closes the window when its command exits, so every exit path here ends in `exec "${SHELL:-/bin/zsh}" -l`: herdr missing, herdr failing to start, and herdr detaching (`ctrl-a q`) all leave a usable prompt with the output still on screen. herdr runs as a child, not `exec`, for exactly that reason.
- **It does not nest.** herdr exports `HERDR_ENV` in every pane and its `allow_nested` defaults to false. `HERDR_AUTOSTART=0` is the manual escape hatch.

Two consequences worth knowing:

- `initial-command`, not `command`, so new windows and `Cmd-T` tabs stay plain shells. Ghostty's docs are explicit that it applies only to the first surface ever created — **close that window and the next one is a plain shell until Ghostty restarts.** That is the accepted cost of the setting.
- **Do not set `shell-integration = zsh` to give the fallback shell Ghostty's cursor/title features.** Because `initial-command`'s basename is not a known shell, `detect` skips injection today. Forcing `zsh` injects `ZDOTDIR`, and since no shell runs before herdr to restore it, that `ZDOTDIR` leaks into the herdr **server** and therefore into every pane's shell — changing every pane to fix cosmetics on a rescue path.

Note that `tests/bats/ghostty_session.bats` unsets `HERDR_ENV`/`HERDR_AUTOSTART` in `setup`. The suite is usually run from inside a herdr pane, which exports the first one; without that, every test takes the nesting guard and passes for the wrong reason.

### `dot_gitignore` vs `.gitignore`
Two gitignore files coexist in this repo. `dot_gitignore` is managed by chezmoi and becomes `~/.gitignore` (the global gitignore). `.gitignore` is the repo's own gitignore and only excludes `system/linux.zsh`. When editing the global gitignore, use `dot_gitignore`.

### Go template notes
- `{{-` strips leading whitespace; `-}}` strips trailing whitespace
- OS detection pattern: `.chezmoi.os` (`"darwin"` / `"linux"`) and `.chezmoi.osRelease.id`
- Scripts guarded by `{{- if (eq .chezmoi.os "darwin") -}}` are no-ops on other platforms

## Tests

`tests/run` (bats + stdlib `unittest`). Full detail in `tests/README.md`; the
parts worth knowing before you touch anything:

- **`bats-core` is the shell runner**, `brew install bats-core` locally. CI
  installs a pinned, checksummed tarball and `bin/bump-deps` tracks the tag as a
  `VERSION` pin, so it cannot rot.
- **Coverage is deliberately uneven.** Most `git-*` helpers are 1–13 line wrappers
  and have no tests; testing them would only restate them. The exception is
  `bin/git-delete-local-merged`, which decides which branches to *destroy* and
  had been silently broken for years. Effort otherwise goes where a
  bug is invisible or dangerous: `bin/secret`'s `shell_quote` (its output is
  `eval`'d by every interactive shell), `bin/herdr-reload-all`'s agent-pane
  exclusion, `bin/ghostty-session`'s guarantee that every path ends at a login
  shell (it is Ghostty's `initial-command`, so a bug there is a terminal that
  will not open), the template traps documented above, and the cross-file
  invariants no linter can see.
- **`security` and `herdr` are stubbed; `jq` is not.** The first two are
  macOS-only or have real side effects. `herdr-reload-all`'s behavior largely
  *is* its jq filters, so stubbing jq would test nothing.
- **`bin/secret`, `bin/herdr-reload-all` and `bin/ghostty-session` end in a sourced-guard** so tests can
  reach individual functions. Use `if/then`, not `[ ... ] && main "$@"` — the
  latter leaves a non-zero status when sourced and `set -e` kills the caller.
  `herdr-reload-all`'s dependency checks live *inside* `main()` for the same
  reason.
- **`test_bump_deps.py` runs against a fixture repo**, not the real tree, which is
  what makes `check_invariants()`'s violation branches reachable at all.
  Registering a new pin in `bump-deps` means adding it to `tests/python/helper.py`
  too — that coupling is intentional.
- **A test that cannot fail is worse than none.** `tests/README.md` ends with a
  table of one-line breakages that must each turn the suite red; each was
  verified by making the breakage and watching the suite fail.

## CI

`.github/workflows/ci.yaml` has six jobs. The non-interactive template defaults (`install_mac_apps: true`, etc.) are intentional for CI coverage.

Every job runs with `permissions: contents: read`, set once at the workflow level. Without it jobs inherit the repository's `default_workflow_permissions`, which is `write` — so `bootstrap` (which pipes a curl'd script into bash) and `apply` (which executes this whole tree) were being handed a read/write `GITHUB_TOKEN` for no reason. Every checkout also sets `persist-credentials: false`, which matters most in `apply`, since it copies the checkout — `.git` included — into `~/.local/share/chezmoi`.

| Job | Runs on | What it gates |
|-----|---------|---------------|
| `lint` | macos + ubuntu | Five checks. **`zsh -n`** over `dot_zshrc`, `dot_zshenv`, every `*/*.zsh` and any zsh-shebang `bin/` script — see below. **`shellcheck`** (pinned v0.11.0, installed from upstream releases so both runners agree) over `install.sh`, `scripts/*.sh`, `bin/*`, `.chezmoiscripts/*.sh`, selected by shebang so `.ps1` and zsh files are skipped; plus every `.chezmoiscripts/**/*.tmpl` rendered through `chezmoi execute-template` first. **`py_compile`** over Python scripts, which shellcheck's shebang selection skips entirely. **`ruff`** (`E9,F,S`, ignoring `S603`/`S607`) over `bin/bump-deps` and `tests/python/` — `py_compile` only proves a file parses, so it cannot see a dead import. **`bump-deps --self-test`**. Strict — the tree was clean when each landed, so a new finding is a regression. |
| `workflows` | ubuntu | Audits the CI configuration itself, which nothing used to check. **`actionlint`** for correctness — and it runs shellcheck over `run:` blocks, ~200 lines of shell no other job sees. **`zizmor`** for security. **`gh actions-lock --verify`** (extension pinned, tracked by `bump-deps`) for the lockfile. Single-platform on purpose: `lint`/`test` are matrixed because the `.chezmoiscripts/{darwin,linux}` templates render per-OS, whereas workflow analysis is platform-independent. Ends with a **canary** — see below. |

**Why `zsh -n` is a separate gate.** shellcheck cannot parse zsh, so nothing else in CI looks at the ~25 files sourced into every interactive shell. That mattered more than it sounds: a parse error in a topic file does **not** hard-fail the shell — zsh reports it and carries on, silently dropping every alias and setting after the error. So a break would ship green and later present as "some of my aliases disappeared". The file list is derived from globs, not hardcoded, so a new topic file is covered automatically. `-n` parses without executing, which is the only safe option given these files alter `PATH`, install hooks and start the prompt.
| `test` | macos + ubuntu | `./tests/run` — bats over the shell, stdlib `unittest` over `bin/bump-deps`. bats-core is pinned to an exact release tarball **with its sha256 verified**, for the same reason shellcheck is pinned: Ubuntu's apt `bats` trails Homebrew's by several minors and they disagree about which helpers exist. Also asserts nothing **skipped** — a missing `jq`/`zsh`/`chezmoi` makes tests skip rather than fail (deliberate, so the suite runs on a half-configured laptop), but on a runner a skip means the job silently tested less than it claims. |
| `secrets` | ubuntu | `gitleaks` over full history (`fetch-depth: 0`). `GITLEAKS_ENABLE_COMMENTS: false` — the action posts PR comments by default, which needs `pull-requests: write`; the job already fails the build on a finding, so the comment adds nothing a red check doesn't. |
| `apply` | macos + ubuntu | Copies **the checkout** into `~/.local/share/chezmoi` and runs `install.sh`, then applies a second time and asserts no drift. |
| `bootstrap` | macos + ubuntu | Push-only. Tests the documented `curl \| bash` path, which necessarily clones `master` from GitHub, so it can only be meaningful post-merge. Needs `DOTFILES_FORCE_RESET=1`. |

**Why the `workflows` job ends with a canary.** zizmor's four most valuable audits — the ones that inspect a commit pin's provenance — are *online*: they need a `GH_TOKEN`. Without one they do not complain. zizmor reports nothing and exits 0, so a job that lost its token would keep going green while checking none of the supply-chain properties it was added for. `tests/fixtures/zizmor/canary.yml` pins a real commit under a deliberately wrong version comment, and the job fails unless `ref-version-mismatch` fires on it. Same reasoning as the `test` job's *Assert nothing was skipped* step. Do not "fix" that fixture's comment — correcting it turns the canary into a check that can never fail.

Three things worth preserving:

- **`apply` tests the checkout, not the remote.** It used to run `install_dotfiles.sh`, which clones `master` from GitHub and discards `actions/checkout` output entirely — so pull requests never tested their own code and fork PRs silently validated `master`.
- **The drift gate is `chezmoi status --exclude=scripts`, not `chezmoi verify`.** The four plain `run_after_` scripts are meant to run on every apply, so they are permanently "pending" and bare `chezmoi verify` can never exit 0.
- **`shellcheck` is installed twice** — in `lint`, and again in `workflows` where actionlint shells out to it. That is why its `bump-deps` pin uses `occurrences: "all"`. The alternative, ubuntu-26.04's preinstalled shellcheck, is unpinned, which is the drift `lint` pins against in the first place.

CI cannot catch macOS-Homebrew-on-`PATH` bugs: GitHub's macOS runners ship Homebrew already on `PATH`, which is exactly why the Apple Silicon bootstrap could break undetected. Test that on a real clean machine or VM.

#### Every network fetch retries, and `invariants.bats` enforces it

A single `apply` job made roughly **300 network requests** — 208 crate downloads to build `git-delta`, 74 apt index and package fetches, plus rustup, lazygit, chezmoi and its 14 externals. (The crates and rustup have since gone — see "Linux installs no Rust toolchain" — but the reasoning below stands.) None of them used to retry. At any realistic per-request failure rate the *job* therefore failed far more often than any one request did, and with four network-heavy jobs (`apply` and `bootstrap` × two platforms) a fully green run was close to a coin flip. The weekly dependency-bump PR nearly always needed a manual re-run: 4 attempts on 2026-09-07, 3 on 2026-09-14. Every recorded failure was an HTTP 503/504 from GitHub or a dropped connection — never a checksum mismatch, never a real defect.

The fix has to work at three levels, because a flag on `curl` reaches only the first:

| Level | Where | How |
|---|---|---|
| Our own requests | `ci.yaml`, `install.sh`, `install_dotfiles.sh`, the linux installs template | `curl --retry 5 --retry-all-errors --connect-timeout 15`, `wget --tries=5 --waitretry=2 --timeout=15` |
| Operations that fetch *internally* | `get.chezmoi.io` and the Homebrew installer (both download a payload after the script we fetched), `chezmoi apply` (externals go through chezmoi's own Go HTTP client, which has **no** retry option — `--refresh-externals` is the only related flag), `git clone` | `scripts/retry.sh <attempts> <cmd…>`, or the duplicated `retry()` in `install_dotfiles.sh` |
| Tool-native knobs | apt, Homebrew | `Acquire::Retries` written once to `/etc/apt/apt.conf.d/80-retries`, `HOMEBREW_CURL_RETRIES=3` |

Three details that look arbitrary and are not:

- **`install.sh` execs the retry wrapper rather than chezmoi.** Retrying is safe because apply is idempotent — and this repo asserts that rather than assuming it, since CI applies a second time and fails on drift. Held to 3 attempts, not 5, because a *genuine* failure re-runs the install scripts each time.
- **`curl | tar` became download-then-extract.** Retrying a pipe is unsafe: curl restarts from byte zero while tar has already consumed the partial body. It also fixed a latent bug — a `run:` block has no `pipefail`, so curl's exit status was discarded and those steps only failed because tar choked on the empty input.
- **`install_dotfiles.sh` duplicates `retry()` instead of calling `scripts/retry.sh`.** It is the documented `curl | bash` entry point, so it runs before the repository holding that helper has been cloned. Keep the two in step.

`--retry-all-errors` means a 404 is retried too, so a genuinely wrong pin fails about 10s slower. That is deliberate: the alternative is not retrying a connection dropped mid-transfer, which is the other signature on record.

The `invariants.bats` test *"every curl and wget invocation asks for retries"* derives its file list from globs and joins backslash continuations before judging, so a multi-line invocation is read as one command and a new workflow or script is covered rather than silently exempt. Do not drop it: removing a retry flag breaks nothing until the next transient outage, which is precisely when nobody wants to be rediscovering this section.
