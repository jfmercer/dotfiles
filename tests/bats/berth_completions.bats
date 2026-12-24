#!/usr/bin/env bats
load helpers/stub.bash

setup() {
    command -v chezmoi >/dev/null || skip "chezmoi not installed"
    setup_sandbox
    home="$BATS_TEST_TMPDIR/home"
    cache="$home/custom cache"
    completion="$cache/zsh/completions/_berth"
    mkdir -p "$home/.local/bin"
    make_stub berth <<'STUB'
echo "berth $*" >> "$STUB_LOG"
[[ $* == 'completion zsh' ]] || exit 1
echo '#compdef berth'
echo 'berth completion tasks'
STUB
    cp "$STUB_BIN/berth" "$home/.local/bin/"
    for name in docker sbx git; do
        make_stub "$name" <<'STUB'
echo "$0 $*" >> "$STUB_LOG"
exit 1
STUB
    done
}

apply_hook() {
    local config="$BATS_TEST_TMPDIR/config.yaml" hook="$BATS_TEST_TMPDIR/hook"
    printf 'data:\n  %s\n' "$1" > "$config"
    {
        printf '{{ $_ := set .chezmoi "os" "%s" }}' "${2:-darwin}"
        cat "$REPO_ROOT/.chezmoiscripts/darwin/run_after_98_berth_completions.sh.tmpl"
    } | chezmoi -S "$REPO_ROOT" -D "$home" -c "$config" execute-template > "$hook" || return 1
    HOME="$home" XDG_CACHE_HOME="$cache" bash "$hook"
}

@test "repeat apply installs only static Berth completions in the shared cache" {
    apply_hook 'work: false'
    assert_equal "$(cat "$completion")" $'#compdef berth\nberth completion tasks'
    touch "$cache/zsh/zcompdump"
    apply_hook 'work: false'
    assert_equal "$(cat "$completion")" $'#compdef berth\nberth completion tasks'
    [ -f "$cache/zsh/zcompdump" ]
    [ "$(stub_calls | sort -u)" = "berth completion zsh" ]
}

@test "missing managed binary and Linux skip completion generation even with berth on PATH" {
    apply_hook 'work: false' linux
    mv "$home/.local/bin/berth" "$home/saved"
    apply_hook 'work: false'
    [ ! -e "$completion" ]
    [ ! -s "$STUB_LOG" ]
}

@test "retirement removes only the unchanged managed completion without invoking Berth" {
    for setting in 'work: true' 'work: "false"' 'email: old'; do
        apply_hook 'work: false'
        [ -f "$completion" ]
        : > "$STUB_LOG"
        apply_hook "$setting"
        [ ! -e "$completion" ]
        [ ! -s "$STUB_LOG" ]
    done
    apply_hook 'work: false'
    echo custom > "$completion"
    apply_hook 'work: true'
    assert_equal "$(cat "$completion")" custom
}

# Exercise the actual startup and compinit cache with empty prompt and plugins.
startup() {
    env -i HOME="$home" XDG_CACHE_HOME="$cache" STUB_LOG="$STUB_LOG" PATH="$PATH" \
        zsh -fic 'setopt extendedglob; source "$1"; print -r -- "${_comps[berth]-absent}"' zsh "$REPO_ROOT/dot_zshrc"
}

@test "new shells see install and retirement immediately without discovery or Docker" {
    command -v zsh >/dev/null || skip "zsh not installed"
    mkdir -p "$home/.local/share/chezmoi/zsh"
    touch "$home/.local/share/chezmoi/zsh/prompt.zsh"
    for plugin in zsh-autosuggestions zsh-completions zsh-syntax-highlighting zsh-history-substring-search zsh-z; do
        mkdir -p "$home/.local/zsh-plugins/$plugin"
        touch "$home/.local/zsh-plugins/$plugin/$plugin.plugin.zsh"
    done
    assert_equal "$(startup)" absent
    [ -s "$cache/zsh/zcompdump" ]
    apply_hook 'work: false'
    : > "$STUB_LOG"
    assert_equal "$(startup)" _berth
    assert_equal "$(startup)" _berth
    apply_hook 'work: true'
    assert_equal "$(startup)" absent
    [ ! -s "$STUB_LOG" ]
}

@test "a malformed generator response cannot publish a partial completion over a working one" {
    apply_hook 'work: false'
    cp "$completion" "$home/original"
    printf '#!/bin/sh\necho broken\n' > "$home/.local/bin/berth"
    run apply_hook 'work: false'
    assert_failure
    cmp "$home/original" "$completion"
}

@test "alternate destinations never inherit a cache in another home" {
    cache="$BATS_TEST_TMPDIR/other-home/.cache"
    apply_hook 'work: false'
    [ ! -e "$cache" ]
    [ -s "$home/.cache/zsh/completions/_berth" ]
}
