#!/usr/bin/env bats
load helpers/stub.bash

setup() {
    command -v chezmoi >/dev/null || skip "chezmoi not installed"
    setup_sandbox
    local src="$BATS_TEST_TMPDIR/src" home="$BATS_TEST_TMPDIR/home"
    local config="$BATS_TEST_TMPDIR/config.yaml"
    local hook="$REPO_ROOT/.chezmoiscripts/darwin/run_after_27_sbx_ssh.sh.tmpl"
    socket_dir="$home/Library/Group Containers/2BUA8C4S2C.com.1password/t"
    mkdir -p "$src/.chezmoiscripts" "$socket_dir"
    # Exercise chezmoi's real script scheduling on both CI platforms.
    { echo '{{ $_ := set .chezmoi "os" "darwin" -}}'; cat "$hook"; } > "$src/.chezmoiscripts/${hook##*/}"
    printf 'data:\n  work: false\n' > "$config"
    apply=(chezmoi -S "$src" -D "$home" -c "$config" --persistent-state "$BATS_TEST_TMPDIR/state" apply)
    export SOCKET_SETTING="$BATS_TEST_TMPDIR/setting"
    : > "$SOCKET_SETTING"
    make_stub sbx <<'STUB'
echo "$*" >> "$STUB_LOG"
case "$*" in
    'settings get ssh.agentSocketPath') cat "$SOCKET_SETTING" ;;
    'settings set ssh.agentSocketPath '*) printf '%s\n' "$4" > "$SOCKET_SETTING" ;;
    *) exit 1 ;;
esac
STUB
}

@test "a later apply reports a custom socket without changing it or restarting Docker" {
    "${apply[@]}"
    [ ! -s "$STUB_LOG" ]

    # Bind by basename to stay below the Unix socket path limit.
    (cd "$socket_dir" && python3 -c 'import socket; socket.socket(socket.AF_UNIX).bind("agent.sock")')
    run "${apply[@]}"
    assert_success
    [ "$(cat "$SOCKET_SETTING")" = "$socket_dir/agent.sock" ]
    [ "$(stub_calls)" = $'settings get ssh.agentSocketPath\nsettings set ssh.agentSocketPath '"$socket_dir/agent.sock" ]
    [[ "$output" == *"sbx daemon restart"* ]]

    : > "$STUB_LOG"
    run "${apply[@]}"
    assert_success
    [[ "$output" != *"sbx daemon restart"* ]]
    [[ "$output" != *"ssh.agentSocketPath"* ]]

    echo '/custom agent.sock' > "$SOCKET_SETTING"
    run "${apply[@]}"
    assert_success
    [[ "$output" == *"ssh.agentSocketPath"*"/custom agent.sock"* ]]
    [[ "$output" != *"sbx daemon restart"* ]]
    [ "$(cat "$SOCKET_SETTING")" = '/custom agent.sock' ]
    [ "$(stub_calls)" = $'settings get ssh.agentSocketPath\nsettings get ssh.agentSocketPath' ]
}
