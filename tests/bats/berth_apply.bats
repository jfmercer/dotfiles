#!/usr/bin/env bats
load helpers/stub.bash
load helpers/berth.bash

setup() {
    command -v chezmoi >/dev/null || skip "chezmoi not installed"
    setup_sandbox
    export HOME="$BATS_TEST_TMPDIR/home" ASSET="$BATS_TEST_TMPDIR/asset"
    export XDG_CACHE_HOME="$HOME/.cache"
    unset BERTH_ARTIFACT
    src="$BATS_TEST_TMPDIR/src"
    hooks="$src/.chezmoiscripts/darwin"
    policy="$HOME/.config/berth/config.toml"
    kit="$HOME/.config/berth/kit"
    completion="$XDG_CACHE_HOME/zsh/completions/_berth"
    dump="$XDG_CACHE_HOME/zsh/zcompdump"
    binary="$HOME/.local/bin/berth"
    task="$HOME/.local/state/berth/tasks/task.json"
    mkdir -p "$hooks" "${task%/*}"
    echo pending > "$task"
    stage_berth_source "$src"
    for hook in "$REPO_ROOT"/.chezmoiscripts/darwin/*berth*.tmpl; do
        {
            printf '{{ $_ := set .chezmoi "os" "darwin" }}{{ $_ := set .chezmoi "arch" "arm64" }}'
            cat "$hook"
        } > "$hooks/${hook##*/}"
    done
    make_stub curl <<'STUB'
cat "$ASSET" > "${!#}"
STUB
    # Instrument PATH lookups, staged downloads and the installed binary alike.
    make_stub berth <<'STUB'
policy="$HOME/.config/berth/config.toml"
id=$(sed -n 's/^activation_id = "\(.*\)"$/\1/p' "$policy")
if ! grep -qx 'enabled = true' "$policy" || ! grep -qx 'managed = true' "$policy"; then
    id=inactive
fi
echo "$id $*" >> "$STUB_LOG"
if [[ "$*" == "${INTERRUPT_DURING:-}" ]]; then
    kill -TERM "$(cat "$HOME/hook.pid")" || exit 1
    sleep 1
    echo survived >> "$STUB_LOG"
fi
case "$*" in
    version) echo "berth v1.0.0 (machine schema ${SCHEMA:-1})" ;;
    'completion zsh') echo '#compdef berth' ;;
    *) exit 1 ;;
esac
STUB
    cp "$STUB_BIN/berth" "$ASSET"
    pin_berth_artifact "$ASSET" v1.0.0 "$src/scripts/berth-pin.json"
}

apply_profile() {
    local config="$BATS_TEST_TMPDIR/chezmoi.yaml"
    printf 'data:\n  email: dev@example.org\n  work: %s\n' "$1" > "$config"
    chezmoi -c "$config" -S "$src" -D "$HOME" --persistent-state "$HOME/state" apply
}

active_id() {
    sed -n 's/^activation_id = "\(.*\)"$/\1/p' "$policy"
}

assert_active() {
    local id
    id=$(active_id)
    [ -n "$id" ]
    assert_equal "$(stub_calls)" "$id version"$'\n'"$id completion zsh"
    cmp "$ASSET" "$binary"
    [ -x "$binary" ]
    [ -s "$kit/.dotfiles-managed" ]
    [ -s "$kit/gitconfig" ]
    grep -qx '#compdef berth' "$completion"
    assert_equal "$(cat "$task")" pending
}

assert_retired() {
    grep -qx 'enabled = false' "$policy"
    [ -z "$(active_id)" ]
    [ ! -e "$kit" ]
    [ ! -e "$completion" ]
    [ ! -s "$STUB_LOG" ]
    assert_equal "$(cat "$task")" pending
}

@test "full personal, repeat, work and personal applies invoke Berth only under the committed activation" {
    apply_profile false
    assert_active
    first=$(active_id)
    : > "$STUB_LOG"
    apply_profile false
    assert_active
    assert_equal "$(active_id)" "$first"
    : > "$STUB_LOG"
    apply_profile true
    assert_retired
    apply_profile false
    assert_active
    [ "$(active_id)" != "$first" ]
}

prepare_reactivation() {
    apply_profile false
    retired_id=$(active_id)
    : > "$STUB_LOG"
    apply_profile true
    assert_retired
}

@test "reactivation rejects corrupt downloads and kit conflicts without running Berth" {
    prepare_reactivation
    mv "$binary" "$HOME/previous"
    echo '# corrupt' >> "$ASSET"
    run apply_profile false
    assert_failure
    assert_output_contains 'SHA-256 mismatch'
    assert_retired
    [ ! -e "$binary" ]
    cp "$HOME/previous" "$ASSET"
    ln -s "$HOME" "$kit"
    run apply_profile false
    assert_failure
    unlink "$kit"
    assert_retired
}

@test "installer cleanup warns without changing the result of reactivation" {
    apply_profile true
    assert_retired
    # Leave the download accessible but make recursive removal refuse its parent.
    make_stub curl <<'STUB'
stage=$(dirname "${!#}")
[[ "$stage" == "$HOME/.local/bin/"?* ]] || exit 1
cat "$ASSET" > "${!#}"
mv "$stage" "$stage.saved" && ln -s "$stage.saved" "$stage"
STUB
    cp "$ASSET" "$HOME/verified"
    echo '# corrupt' >> "$ASSET"
    run apply_profile false
    assert_failure
    assert_output_contains 'SHA-256 mismatch'
    assert_output_contains "Review private staging files at $HOME/.local/bin/"
    assert_retired

    cp "$HOME/verified" "$ASSET"
    run apply_profile false
    assert_success
    assert_output_contains "Review private staging files at $HOME/.local/bin/"
    assert_active
}

assert_rollback_and_retry() {
    local first="$1" failed expected
    failed=$(head -1 "$STUB_LOG" | cut -d ' ' -f1)
    [[ "$failed" =~ ^[a-f0-9-]{36}$ && "$failed" != "$first" ]]
    expected="$failed version"
    if [[ "$2" == 'completion zsh' ]]; then
        expected+=$'\n'"$failed completion zsh"
    fi
    assert_equal "$(stub_calls)" "$expected"
    : > "$STUB_LOG"
    assert_retired
    apply_profile false
    assert_active
    [[ "$(active_id)" != "$first" && "$(active_id)" != "$failed" ]]
}

@test "a version failure rolls back reactivation and the retry rotates the ID again" {
    prepare_reactivation
    SCHEMA=2 run apply_profile false
    assert_failure
    assert_output_contains 'machine schema'
    assert_rollback_and_retry "$retired_id" version
}

interrupted_reactivation() {
    prepare_reactivation

    REAL_PYTHON="$(command -v python3)"
    export REAL_PYTHON
    make_stub python3 <<'STUB'
echo "$$" > "$HOME/hook.pid"
exec "$REAL_PYTHON" "$@"
STUB
    INTERRUPT_DURING="$1" run apply_profile false
    assert_failure
    assert_rollback_and_retry "$retired_id" "$1"
}

@test "termination during version checks stops Berth and retires the failed activation" {
    interrupted_reactivation version
}

@test "termination during completion generation stops Berth and retires the failed activation" {
    interrupted_reactivation 'completion zsh'
}

@test "failed dump invalidation rolls back reactivation and the retry clears the stale dump" {
    prepare_reactivation

    mkdir "$dump"
    run apply_profile false
    assert_failure
    assert_output_contains 'zcompdump'
    rmdir "$dump"
    echo stale > "$dump"
    assert_rollback_and_retry "$retired_id" 'completion zsh'
    [ ! -e "$dump" ]
}

@test "work retries dump invalidation before retiring the managed completion" {
    apply_profile false
    : > "$STUB_LOG"
    mkdir "$dump"
    run apply_profile true
    assert_failure
    assert_output_contains 'zcompdump'
    grep -qx 'enabled = false' "$policy"
    [ ! -s "$STUB_LOG" ]
    [ -f "$completion" ]

    rmdir "$dump"
    echo stale > "$dump"
    apply_profile true
    assert_retired
    [ ! -e "$dump" ]
}
