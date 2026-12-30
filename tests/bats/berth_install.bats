#!/usr/bin/env bats
load helpers/stub.bash
load helpers/berth.bash

setup() {
    setup_sandbox
    home="$BATS_TEST_TMPDIR/home"
    binary="$home/.local/bin/berth"
    source_dir="$BATS_TEST_TMPDIR/source"
    mkdir -p "$source_dir/scripts" "$home"
    cp "$REPO_ROOT/scripts/berth-install.py" "$source_dir/scripts/"
    pin="$source_dir/scripts/berth-pin.json"
    export BERTH_ARTIFACT="$BATS_TEST_TMPDIR/artifact"
    artifact v1.0.0
}

artifact() {
    cat > "$BERTH_ARTIFACT" <<SCRIPT
#!/bin/sh
echo "\$*" >> "\$STUB_LOG"
echo "berth $1 (machine schema ${2:-1})"
SCRIPT
    pin_berth_artifact "$BERTH_ARTIFACT" "$1" "$pin"
}

install_berth() {
    env PATH="$(only_stubs python3)" python3 -I "$source_dir/scripts/berth-install.py" "$home" arm64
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
    make_stub gh <<'STUB'
echo "$*" >> "$STUB_LOG"
cat "$ASSET" > "${!#}"
STUB
    export ASSET="$BERTH_ARTIFACT"
    unset BERTH_ARTIFACT
    install_berth
    grep -F 'release download v1.0.0 --repo github.com/jfmercer/berth --pattern berth-v1.0.0-darwin-arm64 --output ' "$STUB_LOG"
    cp "$binary" "$home/previous"
    export BERTH_ARTIFACT="$ASSET"
    artifact v2.0.0
    unset BERTH_ARTIFACT
    install_berth
    grep -F 'release download v2.0.0' "$STUB_LOG"
    cmp "$ASSET" "$binary"
    export BERTH_ARTIFACT="$ASSET"
    artifact v1.0.0
    install_berth
    cmp "$home/previous" "$binary"
}

@test "failed GitHub access preserves the installed binary and receipt" {
    install_berth
    cp "$binary" "$home/previous"
    cp "${binary%/*}/.berth.sha256" "$home/receipt"
    artifact v2.0.0
    unset BERTH_ARTIFACT
    make_stub gh <<'STUB'
exit 4
STUB
    run install_berth
    assert_failure
    assert_output_contains 'gh auth status'
    cmp "$home/previous" "$binary"
    cmp "$home/receipt" "${binary%/*}/.berth.sha256"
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

@test "missing bytes and a mismatched executable version leave no install or receipt" {
    pin_berth_artifact "$BERTH_ARTIFACT" v2.0.0 "$pin"
    run install_berth
    assert_failure
    assert_output_contains 'unexpected executable version'
    [ ! -e "$binary" ]
    [ ! -e "${binary%/*}/.berth.sha256" ]

    export BERTH_ARTIFACT="$home/absent"
    run install_berth
    assert_failure
    [ ! -e "$binary" ]
    [ ! -e "${binary%/*}/.berth.sha256" ]
}
