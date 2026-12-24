#!/usr/bin/env bats
load helpers/stub.bash

setup() {
    command -v chezmoi >/dev/null || skip "chezmoi not installed"
    setup_sandbox
    home="$BATS_TEST_TMPDIR/home"
    binary="$home/.local/bin/berth"
    source_dir="$BATS_TEST_TMPDIR/source"
    mkdir -p "$source_dir/scripts" "$home"
    cp "$REPO_ROOT/scripts/berth-install.py" "$source_dir/scripts/"
    pin="$source_dir/scripts/berth-pin.json"
    export BERTH_ARTIFACT="$BATS_TEST_TMPDIR/artifact"
    os=darwin
    work='work: false'
    artifact v1.0.0
}

artifact() {
    cat > "$BERTH_ARTIFACT" <<SCRIPT
#!/bin/sh
echo "\$*" >> "\$STUB_LOG"
echo "berth $1 (machine schema ${2:-1})"
SCRIPT
    digest=$(shasum -a 256 < "$BERTH_ARTIFACT")
    printf '{"version":"%s","sha256":{"arm64":"%s"}}\n' "$1" "${digest%% *}" > "$pin"
}

install_berth() {
    printf 'data:\n  %s\n' "$work" > "$source_dir/config.yaml"
    { printf '{{ $_ := set .chezmoi "os" "%s" }}{{ $_ := set .chezmoi "arch" "arm64" }}' "$os"
      cat "$REPO_ROOT/.chezmoiscripts/darwin/run_after_97_berth_install.sh.tmpl"
    } | chezmoi -c "$source_dir/config.yaml" -S "$source_dir" -D "$home" execute-template > "$home/hook" || return 1
    env PATH="$(only_stubs python3)" bash "$home/hook"
}

@test "clean personal install verifies a local artifact without Go or GitHub" {
    install_berth
    cmp "$BERTH_ARTIFACT" "$binary"
    [ -x "$binary" ]
    [ "$(stub_calls)" = version ]
}

@test "a failed upgrade preserves the previous binary, which works offline on rollback" {
    install_berth
    cp "$binary" "$home/previous"
    cp "$pin" "$home/old.json"
    artifact v2.0.0
    echo '# corrupt' >> "$BERTH_ARTIFACT"
    run install_berth
    assert_failure
    assert_output_contains 'SHA-256 mismatch'
    [ "$(stub_calls)" = version ]
    cmp "$home/previous" "$binary"

    artifact v2.0.0 2
    run install_berth
    assert_failure
    assert_output_contains 'machine schema'
    cmp "$home/previous" "$binary"
    cp "$home/old.json" "$pin"
    unset BERTH_ARTIFACT
    install_berth
    cmp "$home/previous" "$binary"
}

@test "release download selects the pinned Darwin architecture and allows a verified downgrade" {
    make_stub curl <<'STUB'
echo "$*" >> "$STUB_LOG"
cat "$ASSET" > "${!#}"
STUB
    export ASSET="$BERTH_ARTIFACT"
    unset BERTH_ARTIFACT
    install_berth
    grep -F 'https://github.com/jfmercer/berth/releases/download/v1.0.0/berth-v1.0.0-darwin-arm64' "$STUB_LOG"
    cp "$binary" "$home/previous"
    export BERTH_ARTIFACT="$ASSET"
    artifact v2.0.0
    install_berth
    cmp "$ASSET" "$binary"
    artifact v1.0.0
    install_berth
    cmp "$home/previous" "$binary"
}

@test "a standalone or edited binary requires explicit relocation before installation" {
    mkdir -p "$(dirname "$binary")"
    echo standalone > "$binary"
    run install_berth
    assert_failure
    assert_output_contains 'move'
    [ "$(cat "$binary")" = standalone ]
    mv "$binary" "$home/standalone"
    install_berth
    echo '# new build' >> "$binary"
    run install_berth
    assert_failure
    grep -F '# new build' "$binary"
}

@test "unexpected entries at either install path survive an aborted install" {
    mkdir -p "$(dirname "$binary")"
    ln -s "$home/missing" "$binary"
    run install_berth
    assert_failure
    assert_output_contains "$binary"
    [ -L "$binary" ]

    mv "$binary" "$home/old-link"
    receipt="$home/.local/bin/.berth.sha256"
    mkdir "$receipt"
    run install_berth
    assert_failure
    assert_output_contains "$receipt"
    [ -d "$receipt" ]
    [ ! -e "$binary" ]
}
