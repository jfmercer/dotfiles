#!/usr/bin/env bats
load helpers/stub.bash
load helpers/berth.bash

setup() {
    command -v chezmoi >/dev/null || skip "chezmoi not installed"
    setup_sandbox
    home="$BATS_TEST_TMPDIR/home"
    mkdir "$home"
    dir="$home/.config/berth"
    policy="$dir/config.toml"
    config="$BATS_TEST_TMPDIR/config.yaml"
    os=darwin
    ineligible=('work: true' 'work: "false"' 'work: 0' 'email: old')
    id=550e8400-e29b-41d4-a716-446655440000
    active=$'schema_version = 1\nenabled = true\nmanaged = true\nactivation_id = "'"$id"'"'
    standalone_disabled=$'schema_version = 1\nenabled = false'
    disabled="$standalone_disabled"$'\nmanaged = true'
    make_stub sbx <<'STUB'
echo sbx >> "$STUB_LOG"
exit 1
STUB
    stage_berth_source "$BATS_TEST_TMPDIR/policy-src"
    cm=("$(command -v chezmoi)" -S "$BATS_TEST_TMPDIR/policy-src" -D "$home" -c "$config")
}

render() {
    { printf '{{ $_ := set .chezmoi "os" "%s" }}' "$os"; cat "$REPO_ROOT/.chezmoiscripts/darwin/$1.sh.tmpl"; } |
        "${cm[@]}" execute-template > "$BATS_TEST_TMPDIR/hook"
}

provision() {
    local hook
    if [[ $1 == "work: false" ]]; then set -- "$1"$'\n  email: dev@example.org'; fi
    printf 'data:\n  %s\n' "$1" > "$config"
    for hook in run_before_00_berth run_after_99_berth; do
        render "$hook" || return 1
        env PATH="$(only_stubs python3)" bash "$BATS_TEST_TMPDIR/hook" || return 1
    done
}

policy_email() {
    "${cm[@]}" execute-template '{{ (fromToml (include (joinPath .chezmoi.destDir ".config/berth/config.toml"))).git.email }}'
}

seed() {
    mkdir -p -m 700 "$dir"
    printf '%s\n' "$1" > "$policy"
    chmod 600 "$policy"
}

@test "only Boolean false activates and reactivation retires the prior ID" {
    provision 'work: false'
    grep -qx 'managed = true' "$policy"
    grep -qx 'enabled = true' "$policy"
    grep -Eq '^activation_id = "[a-f0-9-]{36}"$' "$policy"
    cp "$policy" "$home/original"
    provision 'work: false'
    cmp "$home/original" "$policy"
    provision 'work: true'
    [ "$(cat "$policy")" = "$disabled" ]
    provision 'work: false'
    grep -qx 'enabled = true' "$policy"
    run cmp -s "$home/original" "$policy"
    [ "$status" -eq 1 ]
}

@test "ineligible Macs distinguish absent installs and preserve disabled files" {
    for setting in "${ineligible[@]}"; do
        provision "$setting"
        [ ! -e "$dir" ]
    done
    make_stub berth <<'STUB'
echo berth >> "$STUB_LOG"
exit 1
STUB
    provision 'work: false'
    grep -qx 'enabled = true' "$policy"
    for setting in "${ineligible[@]}"; do
        mv "$policy" "$home/prior"
        provision "$setting"
        [ "$(cat "$policy")" = "$disabled" ]
        for state in "$disabled" "$standalone_disabled"; do
            seed "$state"
            provision "$setting"
            [ "$(cat "$policy")" = "$state" ]
        done
    done
    [ ! -s "$STUB_LOG" ]
}

@test "standalone and invalid policy block activation and get private backups before revocation" {
    for prior in "${active/managed = true/managed = false}" 'secret = "hidden"' 'bad [' \
        "$active"$'\nenabled = true' "${active/$id/invalid}" "${active/1/true}"; do
        seed "$prior"
        run provision 'work: false'
        assert_failure
        [[ "$output" != *hidden* ]]
        [ "$(cat "$policy")" = "$prior" ]
        for setting in "${ineligible[@]}"; do
            seed "$prior"
            provision "$setting"
            [ "$(cat "$policy")" = "$disabled" ]
            local backups=("$dir"/config.toml.bak.*)
            [ "${#backups[@]}" -eq 1 ]
            [ "$(cat "${backups[0]}")" = "$prior" ]
            [ -n "$(find "${backups[0]}" -user "$(id -un)" -perm 0600)" ]
            mv "${backups[0]}" "$home/last"
        done
    done
    seed "$standalone_disabled"
    run provision 'work: false'
    assert_failure
    [[ "$output" == *adopt* ]]
}

@test "activation stages private kit and policy, retirement preserves edits and task data" {
    mkdir -p "$home/.local/state/berth/tasks"
    touch "$home/.local/state/berth/tasks/task.json"
    provision 'work: false'
    for path in "$dir" "$dir/kit"; do
        [ -n "$(find "$path" -type d -user "$(id -un)" -perm 0700)" ]
    done
    local marker="$dir/kit/.dotfiles-managed"
    for path in "$marker" "$policy"; do
        [ -n "$(find "$path" -user "$(id -un)" -perm 0600)" ]
    done
    touch "$dir/kit/extra"
    provision 'work: true'
    [ ! -e "$marker" ]
    [ -f "$dir/kit/extra" ]
    provision 'work: false'
    echo edited >> "$marker"
    provision 'work: true'
    grep -q edited "$marker"
    [ -f "$home/.local/state/berth/tasks/task.json" ]
}

@test "unsafe policy paths fail visibly in both directions without following links" {
    seed "$active"
    for path in "$policy" "$dir" "$home/.config"; do
        mv "$path" "$home/target"
        ln -s "$home/target" "$path"
        for setting in 'work: false' 'work: true'; do
            run provision "$setting"
            assert_failure
            if [[ $setting == 'work: true' ]]; then
                [[ "$output" == *"may still be active"* ]]
            fi
            [ "$(cat "$policy")" = "$active" ]
        done
        unlink "$path"
        mv "$home/target" "$path"
    done
    chmod 644 "$policy"
    run provision 'work: false'
    assert_failure
    chmod 600 "$policy"
    chmod 777 "$dir"
    run provision 'work: true'
    assert_failure
}

@test "a kit symlink blocks activation but cannot prevent revocation" {
    seed "$disabled"
    mkdir "$home/elsewhere"
    ln -s "$home/elsewhere" "$dir/kit"
    run provision 'work: false'
    assert_failure
    [ "$(cat "$policy")" = "$disabled" ]
    seed "$active"
    run provision 'work: true'
    [ "$(cat "$policy")" = "$disabled" ]
    [ -z "$(ls -A "$home/elsewhere")" ]
}

@test "Linux skips all prior policies, even with Berth installed" {
    os=linux
    provision 'work: false'
    [ ! -e "$dir" ]
    make_stub berth <<'STUB'
echo berth >> "$STUB_LOG"
STUB
    for setting in 'work: false' 'work: true' 'email: old'; do
        provision "$setting"
        [ ! -e "$dir" ]
    done
    for state in "$active" "$disabled" "${active/managed = true/managed = false}" \
        "$standalone_disabled" 'malformed'; do
        seed "$state"
        for setting in 'work: true' 'work: false'; do
            provision "$setting"
            [ "$(cat "$policy")" = "$state" ]
        done
    done
    [ ! -s "$STUB_LOG" ]
}

@test "managed policy is replaced atomically in both directions" {
    for setting in "${ineligible[@]}"; do
        seed "$active"
        exec 8< "$policy"
        provision "$setting"
        [ "$(cat <&8)" = "$active" ]
        [ "$(cat "$policy")" = "$disabled" ]
        exec 8< "$policy"
        provision 'work: false'
        [ "$(cat <&8)" = "$disabled" ]
        grep -qx 'enabled = true' "$policy"
        exec 8<&-
        run grep -q "$id" "$policy"
        [ "$status" -eq 1 ]
    done
}

@test "backup and candidate write failures leave the old policy intact" {
    for prior in "$active" 'malformed'; do
        seed "$prior"
        printf 'data:\n  work: true\n' > "$config"
        render run_before_00_berth
        run bash -c 'ulimit -f 0; exec bash "$1"' _ "$BATS_TEST_TMPDIR/hook"
        assert_failure
        [[ "$output" == *"may still be active"* ]]
        [ "$(cat "$policy")" = "$prior" ]
    done
}

# Stage only the selected hooks and retain chezmoi state across applies.
setup_darwin_apply() {
    local hook
    src="$BATS_TEST_TMPDIR/src"
    scripts="$src/.chezmoiscripts/darwin"
    mkdir -p "$scripts"
    for hook in "$@"; do
        { printf '{{ $_ := set .chezmoi "os" "darwin" }}'; cat "$hook"; } > "$scripts/${hook##*/}"
    done
    apply=(chezmoi -c "$config" -S "$src" -D "$home" --persistent-state "$home/state" apply)
}

setup_berth_apply() {
    setup_darwin_apply "$REPO_ROOT"/.chezmoiscripts/darwin/*_berth.sh.tmpl
    stage_berth_source "$src"
}

@test "real apply revokes before Homebrew and activates only after unrelated setup succeeds" {
    setup_berth_apply
    seed "$active"
    printf 'data:\n  work: true\n' > "$config"
    printf '#!/bin/sh\nexit 1\n' > "$scripts/run_onchange_before_10_homebrew.sh.tmpl"
    run "${apply[@]}"
    assert_failure
    [ "$(cat "$policy")" = "$disabled" ]
    mv "$scripts/run_onchange_before_10_homebrew.sh.tmpl" "$scripts/run_onchange_after_31_touch_id_alert.sh.tmpl"
    "${cm[@]}" execute-template --init < "$REPO_ROOT/.chezmoi.yaml.tmpl" > "$config"
    run "${apply[@]}"
    assert_failure
    [ "$(cat "$policy")" = "$disabled" ]
    printf '#!/bin/sh\nexit 0\n' > "$scripts/run_onchange_after_31_touch_id_alert.sh.tmpl"
    "${apply[@]}"
    grep -qx 'enabled = true' "$policy"
}

@test "each personal Mac apply restores Docker clipboard preferences without a socket or restart" {
    setup_darwin_apply "$REPO_ROOT"/.chezmoiscripts/darwin/*_sbx_*.sh.tmpl
    make_stub sbx <<'STUB'
echo "$*" >> "$STUB_LOG"
case "$*" in
    'settings get clipboard.textCopy'|'settings get clipboard.imagePaste') cat "$STUB_BIN/$3" ;;
    'settings set clipboard.textCopy true'|'settings set clipboard.imagePaste true') echo true > "$STUB_BIN/$3" ;;
    *) exit 1 ;;
esac
STUB
    printf 'data:\n  work: false\n' > "$config"
    echo false > "$STUB_BIN/clipboard.textCopy"
    echo false > "$STUB_BIN/clipboard.imagePaste"
    "${apply[@]}"
    for setting in clipboard.textCopy clipboard.imagePaste; do
        assert_equal "$(cat "$STUB_BIN/$setting")" true
        echo false > "$STUB_BIN/$setting"
        : > "$STUB_LOG"
        "${apply[@]}"
        assert_equal "$(cat "$STUB_BIN/$setting")" true
        assert_equal "$(grep '^settings set ' "$STUB_LOG")" "settings set $setting true"
    done
}

@test "Docker clipboard setup skips Linux and Macs without explicit personal classification" {
    for setting in "${ineligible[@]}" 'work: false'; do
        if [[ $setting == 'work: false' ]]; then os=linux; fi
        printf 'data:\n  %s\n' "$setting" > "$config"
        render run_after_26_sbx_clipboard
        [ ! -s "$BATS_TEST_TMPDIR/hook" ]
    done
}

@test "Docker clipboard setup skips an absent sbx" {
    printf 'data:\n  work: false\n' > "$config"
    mv "$STUB_BIN/sbx" "$STUB_BIN/unused"
    # Redirect absolute Homebrew lookups away from any real installation.
    local template="$REPO_ROOT/.chezmoiscripts/darwin/run_after_26_sbx_clipboard.sh.tmpl"
    {
        printf '{{ $_ := set .chezmoi "os" "darwin" }}'
        sed "s|/opt/homebrew/bin|$home|g; s|/usr/local/bin|$home|g" "$template"
    } | env PATH="$(only_stubs chezmoi)" "${cm[@]}" execute-template > "$BATS_TEST_TMPDIR/hook"
    [ ! -s "$BATS_TEST_TMPDIR/hook" ]
}

adopt() {
    if [[ ${1-work: false} == "work: false" ]]; then set -- $'work: false\n  email: dev@example.org'; fi
    printf 'data:\n  %s\n' "$1" > "$config"
    export REAL_CHEZMOI="${cm[0]}" ADOPT_CONFIG="$config" ADOPT_OS="$os"
    make_stub chezmoi <<'STUB'
if [[ $1 == execute-template ]]; then
    { printf '{{ $_ := set .chezmoi "os" "%s" }}' "$ADOPT_OS"; cat; } |
        "$REAL_CHEZMOI" -c "$ADOPT_CONFIG" -S "$REPO_ROOT" -D "$HOME" execute-template || exit 1
    if [[ ${SWITCH_TO_WORK:-} == yes ]]; then
        printf 'data:\n  work: true\n' > "$ADOPT_CONFIG"
    fi
else
    exec "$REAL_CHEZMOI" "$@"
fi
STUB
    HOME="$home" python3 -I "$REPO_ROOT/scripts/berth-policy.py" adopt
}

@test "confirmed adoption backs up standalone settings privately and starts a fresh managed activation" {
    seed "${active/managed = true/managed = false}"$'\n[ssh]\nforward_agent = true\n# hidden'
    cp "$policy" "$home/original"
    run adopt <<<yes
    assert_success
    assert_output_contains "managed"
    assert_output_contains "forward_agent"
    assert_output_contains "activation"
    assert_output_lacks hidden
    local backups=("$dir"/config.toml.bak.*)
    [ "${#backups[@]}" -eq 1 ]
    cmp "$home/original" "${backups[0]}"
    [ -n "$(find "${backups[0]}" -user "$(id -un)" -perm 0600)" ]
    grep -qx 'managed = true' "$policy"
    grep -qx 'enabled = true' "$policy"
    grep -Eq '^activation_id = "[a-f0-9-]{36}"$' "$policy"
    grep -qx 'forward_agent = true' "$policy"
    grep -qx 'required = true' "$policy"
    run grep -F "$id" "$policy"
    [ "$status" -eq 1 ]
    [ -f "$dir/kit/.dotfiles-managed" ]
    cp "$policy" "$home/adopted"
    provision 'work: false'
    cmp "$home/adopted" "$policy"
    [ ! -s "$STUB_LOG" ]
}

@test "adoption requires an eligible Mac and an existing valid standalone policy" {
    run adopt <<<yes
    assert_failure
    [ ! -e "$dir" ]
    for prior in "$disabled" "$active" "malformed"; do
        seed "$prior"
        run adopt <<<yes
        assert_failure
        [ "$(cat "$policy")" = "$prior" ]
    done
    seed "$standalone_disabled"
    for setting in "${ineligible[@]}"; do
        run adopt "$setting" <<<yes
        assert_failure
    done
    os=linux
    run adopt <<<yes
    assert_failure
    [ "$(ls -A "$dir")" = config.toml ]
    os=darwin
    run adopt <<<yes
    assert_success
    grep -qx 'enabled = true' "$policy"
    grep -qx 'managed = true' "$policy"
}

@test "declining adoption or closing input leaves standalone settings untouched" {
    seed "$standalone_disabled"
    cp "$policy" "$home/original"
    for answer in no y ''; do
        run adopt <<<"$answer"
        assert_failure
        assert_output_contains "cancelled"
    done
    run adopt </dev/null
    assert_failure
    assert_output_contains "cancelled"
    cmp "$policy" "$home/original"
    [ "$(ls -A "$dir")" = config.toml ]
}

@test "failed kit preparation after confirmation preserves the standalone file and backup" {
    seed "${active/managed = true/managed = false}"
    cp "$policy" "$home/original"
    mkdir "$home/elsewhere"
    ln -s "$home/elsewhere" "$dir/kit"
    run adopt <<<yes
    assert_failure
    cmp "$policy" "$home/original"
    cmp "$dir"/config.toml.bak.* "$home/original"
    [ -z "$(ls -A "$home/elsewhere")" ]
}

@test "a failed adoption backup blocks activation before kit preparation" {
    seed "$standalone_disabled"
    cp "$policy" "$home/original"
    make_stub chezmoi <<'STUB'
if [[ $1 == execute-template ]]; then
    if [[ $(cat) == *signing_key* ]]; then
        printf '["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f","Test","dev@example.org"]'
    else
        printf true
    fi
else
    exec "$REAL_CHEZMOI" "$@"
fi
STUB
    run env HOME="$home" REAL_CHEZMOI="${cm[0]}" bash -c \
        'ulimit -f 0; exec python3 -I "$REPO_ROOT/scripts/berth-policy.py" adopt' <<<yes
    assert_failure
    assert_output_contains "Type yes"
    cmp "$policy" "$home/original"
    [ ! -e "$dir/kit" ]
}

@test "switching to work mode during adoption prevents activation even after confirmation" {
    seed "$standalone_disabled"
    export SWITCH_TO_WORK=yes
    run adopt <<<yes
    assert_failure
    assert_output_contains "Type yes"
    assert_output_contains "personal Mac"
    [ "$(cat "$policy")" = "$standalone_disabled" ]
    [ "$(ls -A "$dir")" = config.toml ]
}

@test "offline personal policy requires the shared signing key and explicit forwarding" {
    seed "$active"
    provision 'work: false'
    key=$("${cm[@]}" execute-template '{{ .signing_key }}')
    grep -Fx "activation_id = \"$id\"" "$policy"
    grep -Fx '[signing]' "$policy"
    grep -Fx 'required = true' "$policy"
    grep -Fx "public_key = \"$key\"" "$policy"
    grep -Fx '[ssh]' "$policy"
    grep -Fx 'forward_agent = true' "$policy"
    [ ! -s "$STUB_LOG" ]
}

@test "personal kit selects portable Git, Zsh, instructions and the TDD skill" {
    provision 'work: false'
    assert_equal "$(policy_email)" dev@example.org
    kit="$dir/kit"
    key=$("${cm[@]}" execute-template '{{ .signing_key }}')
    gitcfg=(git config --file "$kit/gitconfig")
    assert_equal "$("${gitcfg[@]}" user.name)" "John F. Mercer"
    assert_equal "$("${gitcfg[@]}" user.email)" dev@example.org
    assert_equal "$("${gitcfg[@]}" user.signingkey)" "$key"
    assert_equal "$(cat "$kit/allowed_signers")" "dev@example.org $key"
    assert_equal "$("${gitcfg[@]}" merge.conflictStyle)" zdiff3
    run "${gitcfg[@]}" --get-regexp '^(include|credential|gpg.ssh.program)'
    [ "$status" -eq 1 ]
    grep -F 'bindkey -v' "$kit/aliases.zsh"
    [ -s "$kit/AGENTS.md" ]
    cmp "$REPO_ROOT/.agents/skills/tdd/SKILL.md" "$kit/skills/tdd/SKILL.md"
    [ ! -e "$kit/skills/pr" ]
    [ -z "$(find "$kit" -type f ! -perm 0600)" ]
    [ ! -s "$STUB_LOG" ]
}

@test "a modified kit file blocks refresh before any changes and survives retirement" {
    provision 'work: false'
    cp "$policy" "$home/prior"
    cp "$dir/kit/allowed_signers" "$home/signers"
    echo custom >> "$dir/kit/gitconfig"
    run provision $'work: false\n  email: new@example.org'
    assert_failure
    cmp "$policy" "$home/prior"
    cmp "$dir/kit/allowed_signers" "$home/signers"
    provision 'work: true'
    grep -qx custom "$dir/kit/gitconfig"
    [ ! -e "$dir/kit/allowed_signers" ]
    [ ! -e "$dir/kit/skills" ]
    [ "$(cat "$policy")" = "$disabled" ]
}

@test "RC1 upgrade adds the configured signer and preserves the activation on repeat" {
    local key='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f'
    local profile=$'work: false\n  email: dev+test@example.org\n  signing_key: '"$key"
    seed "$active

[signing]
required = true
public_key = \"$key\"
[ssh]
forward_agent = true"
    provision "$profile"
    grep -Fx "activation_id = \"$id\"" "$policy"
    grep -Fx 'required = true' "$policy"
    assert_equal "$(policy_email)" dev+test@example.org
    assert_equal "$(git config --file "$dir/kit/gitconfig" user.email)" dev+test@example.org
    assert_equal "$(cat "$dir/kit/allowed_signers")" "dev+test@example.org $key"
    cp "$policy" "$home/upgraded"
    provision "$profile"
    cmp "$home/upgraded" "$policy"
}

@test "missing identity leaves Berth disabled and malformed Git policy blocks refresh" {
    seed "$disabled"
    run provision $'work: false\n  git_name: Dev'
    assert_failure
    assert_equal "$(cat "$policy")" "$disabled"
    [ ! -e "$dir/kit" ]
    for fields in 'email = false' 'email = "*@example.org"' 'email = "dev@example.org", other = true' ''; do
        seed "$active
git = { $fields }"
        cp "$policy" "$home/prior"
        run provision 'work: false'
        assert_failure
        cmp "$home/prior" "$policy"
        [ ! -e "$dir/kit" ]
    done
}

@test "personal refresh updates identity under the same ID and rejects invalid inputs" {
    provision 'work: false'
    cp "$policy" "$home/prior"
    for email in '*' '' 'bad..name@example.org' 'dev@.example.org' 'dev@example.'; do
        run provision "work: false
  email: \"$email\""
        assert_failure
    done
    run provision $'work: false\n  email: dev@example.org\n  signing_key: ssh-ed25519 bad'
    assert_failure
    cmp "$policy" "$home/prior"
    grep -q '^dev@example.org ' "$dir/kit/allowed_signers"
    provision $'work: false\n  email: new@example.org'
    assert_equal "$(grep '^activation_id' "$policy")" "$(grep '^activation_id' "$home/prior")"
    assert_equal "$(policy_email)" new@example.org
    grep -q '^new@example.org ' "$dir/kit/allowed_signers"
    assert_equal "$(git config --file "$dir/kit/gitconfig" user.email)" new@example.org
}

@test "an unmanaged name collision is never adopted or deleted" {
    mkdir -p -m 700 "$dir/kit"
    chmod 700 "$dir"
    echo mine > "$dir/kit/AGENTS.md"
    chmod 600 "$dir/kit/AGENTS.md"
    run provision 'work: false'
    assert_failure
    [ ! -e "$policy" ]
    [ ! -e "$dir/kit/gitconfig" ]
    provision 'work: true'
    assert_equal "$(cat "$dir/kit/AGENTS.md")" mine
    [ ! -e "$dir/kit/skills" ]
}

@test "a selected skill cannot escape the source through a linked directory" {
    setup_berth_apply
    mv "$src/.agents/skills/tdd" "$home/outside"
    ln -s "$home/outside" "$src/.agents/skills/tdd"
    printf 'data:\n  work: false\n  email: dev@example.org\n' > "$config"
    run "${apply[@]}"
    assert_failure
    [[ "$output" == *"unsafe kit source"* ]]
    [ ! -e "$policy" ]
}

@test "managed reapply preserves an existing personal workspace preference" {
    seed "$active"$'\n[workspace]\ndirectory = "packages/api"'
    provision 'work: false'
    grep -Fx '[workspace]' "$policy"
    grep -Fx 'directory = "packages/api"' "$policy"
}

@test "another policy writer blocks publication without changing the kit" {
    seed "$disabled"
    printf 'data:\n  work: false\n  email: dev@example.org\n' > "$config"
    render run_after_99_berth
    run python3 - "$dir" "$BATS_TEST_TMPDIR/hook" <<'PY'
import fcntl, os, subprocess, sys
fd = os.open(sys.argv[1], os.O_RDONLY)
fcntl.flock(fd, fcntl.LOCK_EX)
sys.exit(subprocess.run(["bash", sys.argv[2]], timeout=5).returncode)
PY
    assert_failure
    [[ "$output" == *"lock"* ]]
    [ "$(cat "$policy")" = "$disabled" ]
    [ ! -e "$dir/kit" ]
}

@test "failed final policy replacement rolls back a changed kit and its manifest" {
    provision 'work: false'
    cp -R "$dir" "$home/prior"
    mv "$STUB_BIN/python3" "$STUB_BIN/real-python3"
    export POLICY="$policy"
    # Simulate a filesystem failure at the public policy path after the
    # refreshed Git identity has reached disk.
    make_stub python3 <<'STUB'
shift # -I
exec "$STUB_BIN/real-python3" -I - "$@" <<'PY'
import os, pathlib, runpy, sys
policy = pathlib.Path(os.environ["POLICY"])
def fail_publish(event, args):
    if event == "os.rename" and args[1] == str(policy):
        if "new@example.org" in (policy.parent / "kit/gitconfig").read_text():
            raise OSError("simulated policy write failure")
sys.addaudithook(fail_publish)
sys.argv.pop(0)
runpy.run_path(sys.argv[0], run_name="__main__")
PY
STUB
    run provision $'work: false\n  email: new@example.org\n  signing_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f'
    assert_failure
    [[ "$output" == *"simulated policy write failure"* ]]
    diff -r "$home/prior" "$dir"
}

@test "real apply verifies the binary before publishing new policy fields and can revoke offline" {
    setup_berth_apply
    hook="$scripts/run_after_99_berth.sh.tmpl"
    { printf '{{ $_ := set .chezmoi "arch" "arm64" }}'; cat "$hook"; } > "$home/render"
    mv "$home/render" "$hook"
    seed "$active"
    "${cm[@]}" execute-template --init < "$REPO_ROOT/.chezmoi.yaml.tmpl" > "$config"
    export BERTH_ARTIFACT="$home/candidate"
    cat > "$BERTH_ARTIFACT" <<'SCRIPT'
#!/bin/sh
case "$*" in
    version) echo 'berth v1.0.0 (machine schema 1)' ;;
    'completion zsh') echo '#compdef berth' ;;
    *) exit 1 ;;
esac
SCRIPT
    pin_berth_artifact "$BERTH_ARTIFACT" v1.0.0 "$src/scripts/berth-pin.json"
    mv "$BERTH_ARTIFACT" "$home/saved"
    run "${apply[@]}"
    assert_failure
    assert_output_contains 'Berth installation failed'
    [ "$(cat "$policy")" = "$active" ]

    mv "$home/saved" "$BERTH_ARTIFACT"
    "${apply[@]}"
    cmp "$BERTH_ARTIFACT" "$home/.local/bin/berth"
    grep -Fx '[signing]' "$policy"
    echo broken > "$src/scripts/berth-pin.json"
    printf 'data:\n  work: true\n' > "$config"
    "${apply[@]}"
    [ "$(cat "$policy")" = "$disabled" ]
    echo '{}' > "$src/scripts/berth-pin.json"
    mv "$home/.local/bin/berth" "$home/removed"
    "${cm[@]}" execute-template --init < "$REPO_ROOT/.chezmoi.yaml.tmpl" > "$config"
    "${apply[@]}"
    grep -qx 'enabled = true' "$policy"
    [ ! -e "$home/.local/bin/berth" ]
}

@test "managed Codex integrations need explicit personal opt-in and survive reapply" {
    personal=$'work: false\n  email: dev@example.org\n  berth_codex_integrations: '
    provision 'work: false'
    cp "$policy" "$home/default"
    run grep -q integrations "$policy"
    [ "$status" -eq 1 ]
    provision "${personal}true"
    grep -Fqx 'agents.codex.integrations = true' "$policy"
    cp "$policy" "$home/opt-in"
    provision "${personal}true"
    cmp "$home/opt-in" "$policy"
    provision "${personal}false"
    cmp "$home/default" "$policy"
    provision "${personal}\"true\""
    cmp "$home/default" "$policy"
    provision "${personal}true"
    provision $'work: true\n  berth_codex_integrations: true'
    [ "$(cat "$policy")" = "$disabled" ]
}
