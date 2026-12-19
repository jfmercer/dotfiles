# Tests

```bash
tests/run              # everything
tests/run bats         # shell only
tests/run python       # bin/bump-deps only
bats tests/bats/secret.bats            # one suite
cd tests/python && python3 -m unittest # one runner, verbose
```

`tests/` is listed in `.chezmoiignore`, so none of this is copied into `$HOME`.

## Dependencies

| Suite | Needs |
|-------|-------|
| bats suites | `bats-core` (`brew install bats-core`, or the pinned tarball CI installs) |
| `herdr_reload_all.bats` | `jq` |
| `master_ruleset.bats` | Python 3 and `jq` (GitHub CLI is stubbed) |
| `templates.bats` | `chezmoi` |
| `sbx_ssh.bats` | `chezmoi` and Python 3 (Docker Sandboxes is stubbed) |
| `test_bump_deps.py` | python3 only — no pip, no `gh`, no network |

Missing `jq`, `zsh` or `chezmoi` makes the affected tests **skip**, not fail, so
they stay runnable on a half-configured machine. CI asserts separately that
nothing skipped, because a silently hollowed-out suite still reports success.

## What is tested, and why these things

Not everything here is worth a test. Most `git-*` helpers are 1–13 line wrappers
around one git command; testing them would only restate them. What is covered is
the code where a bug is either invisible or dangerous:

- **`bin/secret`** — `shell_quote`'s output is `eval`'d by *every* interactive
  shell via `eval "$(secret env)"` in `~/.localrc`. A quoting bug there is code
  execution at shell startup, not a formatting nit. `helpers/values.bash` holds
  the adversarial values; each one breaks a different naive implementation, and
  each is round-tripped through both bash and zsh.
- **`bin/herdr-reload-all`** — reloading an *agent* pane types `reload` into a
  running agent's prompt. The `select(.agent == null)` filter that prevents it is
  asserted by pane id.
- **`bin/git-delete-local-merged`** — the one `git-*` helper that is not a
  wrapper: it decides which branches to destroy, and it was wrong on both halves
  of that decision for years. It stripped the newlines out of `git branch
  --merged` into a single quoted argument (`error: branch '  topic-a  topic-b'
  not found`, deleting nothing), and it filtered with an unanchored `grep -v
  master`, which skipped `feature/master-fix` and protected nothing named `main`.

  This repo uses squash merges. A single-commit squash can preserve patch
  identity while losing ancestry. Multi-commit squashes usually lose both,
  so the script conservatively retains those branches. The second predicate
  requires patch-identical commits upstream and a missing remote branch.
  It deletes with `git branch -D` because Git sees an unmerged tip. Both signals
  are required, and the suite pins that: dropping either one turns exactly one
  test red (see the table below). Real git against a throwaway repo per test,
  with a bare `origin` and a simulated rebase merge; nothing is stubbed.

  One trap worth knowing if you extend it: replaying a commit onto an unchanged
  master reproduces its hash exactly — same tree, parent, author and committer
  second — so the branch stays an ancestor and the fixture silently tests the
  wrong path. `rebase_merge` moves master on first, which is also what really
  happens while a PR is open.
- **`sbx_ssh.bats`** runs repeated applies against a disposable home to check
  late 1Password socket availability, custom socket reporting and the absence
  of automatic Docker restarts.
- **`templates.bats`** — the traps AGENTS.md documents, several of which have
  already bitten: a bare `#` in `.chezmoi.yaml.tmpl` swallowing the next key, and
  `dot_gitconfig.tmpl` needing `get . "work"` rather than `.work` (a machine
  initialized before the key existed has no `work` entry, and `.work` against
  such a map is a hard error, not a falsy value).
- **`invariants.bats`** — contracts between two files that no linter can see:
  `.chezmoiignore` covering every topic directory, the zsh cache path matching in
  `dot_zshrc` and `zsh/completion.zsh`, tmux↔herdr keybinding parity.
- **`test_bump_deps.py`** — `bump-deps --self-test` already proves in-place
  editing is surgical, but it runs against the real files and cannot reach
  `check_invariants()` at all. These tests use a fixture repo, which makes every
  violation branch reachable.

  The `ACTION` pin class gets disproportionate coverage for its size, because two
  of its failure modes are silent. A pin rewritten in `ci.yaml` but not
  `deps.yaml` leaves the tree inconsistent while `--check` still reports
  "current"; and a tag rewritten without regenerating
  `.github/workflows/actions.lock` leaves a diff that looks complete and a tree
  the runner rejects. So `fixture_repo` carries all three workflow files *and* a
  lockfile, and the tests assert across all four. `relock()` itself shells out
  to `gh actions-lock` and is stubbed; what is tested is that `--apply` calls it
  exactly once and fails loudly when the extension is missing.

  One test here reads the **real** `.github/workflows/deps.yaml` rather than a
  fixture. That workflow greps `--check`'s output to decide between opening a
  pull request and opening the tracking issue, and `--check` prints
  `"{status}: {name} ..."` — two files with nothing else connecting them. A
  status matched by neither grep would be reported by `--check` (exit 1, job
  green) and then acted on by nobody, while the close-the-issue step tidied away
  the previous week's notice on its way past. The test extracts the patterns
  from the workflow and asserts every status `gather()` can emit lands in
  exactly one of them.

## The zizmor canary is CI-only, deliberately

`tests/fixtures/zizmor/canary.yml` is not run by `tests/run`. It is consumed by
the `workflows` job in CI, which is the only place a `GH_TOKEN` exists — and
proving zizmor's *online* audits ran is the fixture's entire purpose. Wiring it
into the local suite would mean it skips on any machine without zizmor, and CI's
"nothing skipped" assertion would then fail for a dependency the `test` job has
no reason to install. See AGENTS.md for what the canary asserts and why.

## How the shell tests avoid the real world

`helpers/stub.bash` puts a per-test directory at the front of `PATH` and writes
executable stubs into it.

- **`security` is always stubbed** (`helpers/keychain.bash`). It is macOS-only, so
  without a stub none of `bin/secret` could be tested on Ubuntu — and a test suite
  must not be able to touch a real login keychain even by accident. `$SECRET_ACCOUNT`
  and `$SECRET_ENV_NAME` are also set to throwaway values as a second line of
  defense.
- **`herdr` is stubbed**; the real one drives live panes. Its `pane run` stub logs
  the pane ids it was given, which is how "no agent pane was reloaded" is asserted.
- **`jq` is deliberately *not* stubbed.** `herdr-reload-all`'s behavior largely
  *is* its jq filters; stubbing jq would test nothing.

To exercise a "dependency not installed" branch, use `only_stubs`:

```bash
run env PATH="$(only_stubs)" "$SCRIPT"
```

That restricts `PATH` for the one invocation. Don't assign to the test shell's
own `PATH` — bats' post-test cleanup shells out to `rm`, and a truncated `PATH`
breaks the harness instead of the code under test.

## Adding a test

New topic directory or `bin/` script? `invariants.bats` derives its file lists
from globs, so most of it covers new files automatically.

For a new suite, `load helpers/stub.bash` gets you `setup_sandbox`, `make_stub`,
`only_stubs`, and the `assert_*` helpers. Scripts that run `main "$@"` need the
sourced-guard that `bin/secret`, `bin/herdr-reload-all` and `bin/ghostty-session`
have before individual functions can be called directly:

```bash
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    main "$@"
fi
```

Use `if/then`, not `[ ... ] && main "$@"` — the latter leaves a non-zero status
as the last command when sourced, and `set -e` then kills the sourcing shell.

## Proving a test bites

A test that cannot fail is worse than no test. Break the thing, watch it go red,
put it back:

| Break | Should fail |
|-------|-------------|
| `bin/secret`: change `shell_quote`'s sed to `s/'/\\'/g` | 3 secret tests |
| `bin/herdr-reload-all`: `select(.agent == null)` → `select(.)` | agent-pane test |
| `bin/ghostty-session`: `"$herdr" \|\| rc=$?` → `"$herdr"` | the non-zero-exit test |
| `bin/git-delete-local-merged`: delete the `master \| main` guard | 4 git-delete-local-merged tests |
| `bin/git-delete-local-merged`: `[ "$patched" -eq 1 ] && [ "$gone" -eq 1 ]` → `[ "$patched" -eq 1 ]` | the remote-still-exists test |
| `bin/git-delete-local-merged`: the same, → `[ "$gone" -eq 1 ]` | the abandoned-branch test |
| `bin/git-delete-local-merged`: `git branch -D` → `git branch -d` | the rebase-merged test |
| `bin/ghostty-session`: drop the final `exec_login_shell` | 4 ghostty-session tests |
| rename `bin/ghostty-session` without editing the Ghostty config | 2 `invariants.bats` tests |
| point the Ghostty config's `theme` at a name with no `terminal/<name>.terminal` | the Terminal.app profile invariant |
| edit the `name` key inside `terminal/Molokai.terminal` | the same test, on the `name` mismatch branch |
| `.chezmoiversion` → `2.99.0` | `test_floor_above_...`, and an invariants test |
| remove `bin/` from `.chezmoiignore` | `invariants.bats` |
| edit `HOMEBREW_CASK_OPTS` in `homebrew/exports.zsh` only | `templates.bats` |
| revert any `actions/checkout` pin in `ci.yaml` to an inline `@<sha> # v7.0.1` | `test_the_real_repo_satisfies_its_own_invariants` |
| change a `uses:` tag in `deps.yaml` without re-running `gh actions-lock` | the same test, and `gh actions-lock --verify` in the `workflows` job |
| drop `deps.yaml` from `ACTION_PINS`'s `files` | `test_rewrites_the_tag`, `test_spans_every_file_in_the_pin`, and the real-repo invariants test |
| drop the lockfile-coverage branch from `check_invariants()` | `test_a_tag_edited_without_relocking_is_caught`, `test_a_new_workflow_outside_the_lockfile_is_caught` |
| drop `unverifiable` from `deps.yaml`'s manual-class grep | `test_the_deps_workflow_routes_every_status_it_can_see` |
| add a status to `gather()` without teaching `deps.yaml` about it | the same test |
| re-sync `dot_config/nvim/lua/config/{options,keymaps}.lua` from the LazyVim starter | the LazyVim customizations invariant |
| `chezmoi add ~/.config/nvim/lazy-lock.json` | the lazy.nvim lockfile invariant |
| add a `*_KEY_FPR` to the linux installs script without registering it in `ANCHOR_PINS` | `test_an_unregistered_key_fingerprint_is_caught`, and `bump-deps --check` |
| `apply_actions`: drop the `relock()` call | `test_two_bumps_relock_once`, `test_a_missing_extension_is_a_problem_not_a_silent_skip` |
| correct `tests/fixtures/zizmor/canary.yml`'s version comment | the `workflows` job's canary step (CI only) |
