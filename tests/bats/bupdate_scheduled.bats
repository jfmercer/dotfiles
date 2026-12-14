#!/usr/bin/env bats
#
# bin/bupdate-scheduled. The trimming is the only logic: it rewrites a log in
# place, so a wrong comparison either deletes everything or never deletes
# anything -- neither of which anyone would notice for days. bupdate itself is
# stubbed via $BUPDATE; the real one upgrades every installed package.

load helpers/stub.bash

setup() {
    setup_sandbox
    LOG="$BATS_TEST_TMPDIR/bupdate.log"
    export BUPDATE_LOG="$LOG"
}

@test "trim_log keeps runs at or after the cutoff and drops older ones" {
    cat >"$LOG" <<'LOG'
stray line from before headers existed
=== bupdate run 100 old ===
old output
=== exit 0 ===
=== bupdate run 200 boundary ===
boundary output
=== bupdate run 300 new ===
new output
LOG
    # shellcheck source=/dev/null
    source "$REPO_ROOT/bin/bupdate-scheduled"
    trim_log "$LOG" 200

    run cat "$LOG"
    assert_output_lacks "stray line"
    assert_output_lacks "old output"
    assert_output_contains "boundary output"
    assert_output_contains "new output"
}

@test "trim_log on a missing log is a no-op" {
    # shellcheck source=/dev/null
    source "$REPO_ROOT/bin/bupdate-scheduled"
    trim_log "$LOG" 200
    [ ! -e "$LOG" ]
}

@test "a run drops entries older than the retention window and appends a new run" {
    old=$(( $(date +%s) - 4 * 24 * 60 * 60 ))
    recent=$(( $(date +%s) - 2 * 24 * 60 * 60 ))
    printf '=== bupdate run %s x ===\nfour days ago\n=== bupdate run %s x ===\ntwo days ago\n' \
        "$old" "$recent" >"$LOG"
    make_stub bupdate <<'STUB'
echo "stub bupdate ran: $*"
exit 3
STUB
    export BUPDATE="$STUB_BIN/bupdate"

    run "$REPO_ROOT/bin/bupdate-scheduled" --greedy
    assert_failure
    [ "$status" -eq 3 ]

    run cat "$LOG"
    assert_output_lacks "four days ago"
    assert_output_contains "two days ago"
    assert_output_contains "stub bupdate ran: --greedy"
    assert_output_contains "=== exit 3 ==="
}
