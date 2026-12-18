#!/usr/bin/env bats

load helpers/stub.bash

setup() {
    command -v jq >/dev/null || skip "jq not installed"
    setup_sandbox
    cd "$BATS_TEST_TMPDIR"
    mkdir -p .github/rulesets scripts
    policy=.github/rulesets/master.json
    cp "$REPO_ROOT/$policy" "$policy"
    cp "$REPO_ROOT/scripts/master-ruleset" scripts/
    echo 42 >.github/rulesets/master.id
    echo '{"id":37028324,"full_name":"jfmercer/dotfiles"}' >repo
    echo '[{"id":42,"name":"master"}]' >list
    live_policy '.rules |= reverse'
    make_stub gh <<'STUB'
set -eu
echo "$*" >>"$STUB_LOG"
[[ $1 == api && $2 == --hostname && $3 == github.com ]] || exit 2
case "$4" in
    repos/jfmercer/dotfiles) cat repo ;;
    repos/jfmercer/dotfiles/rulesets\?includes_parents=false) jq -s . list ;;
    repos/jfmercer/dotfiles/rulesets/42)
        if [[ ${5:-} == --method && $6 == PUT ]]; then
            cat >written
            [[ ${FAIL:-} != put ]] || exit 1
            if [[ ${FAIL:-} != stale ]]; then
                jq '. + {id:42,source_type:"Repository",source:"jfmercer/dotfiles"}' written >live
            fi
        else
            [[ ${FAIL:-} != get ]] || exit 1
            cat live
        fi ;;
    *) exit 2 ;;
esac
STUB
}

live_policy() {
    jq ". + {id:42,source_type:\"Repository\",source:\"jfmercer/dotfiles\",version:3} | $1" "$policy" >live
}

@test "check ignores response metadata and rule ordering" {
    run scripts/master-ruleset check
    assert_success
    assert_output_contains "match"
    ! grep -q PUT "$STUB_LOG"
}

@test "check before provisioning shows missing policy without creating it" {
    rm .github/rulesets/master.id
    echo '[]' >list
    run scripts/master-ruleset check
    assert_failure
    assert_output_contains "missing"
    assert_output_contains "required_signatures"
}

@test "check reports each missing rule and changed parameter" {
    live_policy 'del(.rules[] | select(.type=="creation")) | (.rules[] | select(.type=="pull_request").parameters.required_approving_review_count) = 2'
    run scripts/master-ruleset check
    assert_failure
    assert_output_contains '"creation"'
    assert_output_contains '"required_approving_review_count": 2'
    ! grep -q PUT "$STUB_LOG"
}

@test "check discloses hidden bypass actors while comparing visible rules" {
    live_policy 'del(.bypass_actors)'
    run scripts/master-ruleset check
    assert_success
    assert_output_contains "hidden bypass actors"
}

@test "apply replaces drift once and checks the persisted result" {
    live_policy '.enforcement="disabled"'
    run scripts/master-ruleset apply
    assert_success
    assert_output_contains "Verified"
    jq -e --slurpfile expected "$policy" '. == $expected[0]' <written
    assert_equal "$(grep -c PUT "$STUB_LOG")" 1
    run scripts/master-ruleset apply
    assert_success
    assert_equal "$(grep -c PUT "$STUB_LOG")" 1
}

@test "apply refuses a different repository or ruleset identity before writing" {
    live_policy '.enforcement="disabled"'
    echo '{"id":123,"full_name":"jfmercer/dotfiles"}' >repo
    run scripts/master-ruleset apply
    assert_failure
    assert_output_contains "repository"
    echo '{"id":37028324,"full_name":"jfmercer/dotfiles"}' >repo
    echo 43 >.github/rulesets/master.id
    run scripts/master-ruleset apply
    assert_failure
    assert_output_contains "ID"
    rm .github/rulesets/master.id
    run scripts/master-ruleset apply
    assert_failure
    assert_output_contains "ID"
    ! grep -q PUT "$STUB_LOG"
}

@test "apply refuses unsafe live targets and hidden actors" {
    for change in '.name="other"' '.id=41' '.source="other/repo"' '.source_type="Organization"' \
                  '.target="tag"' '.conditions.ref_name.include=["refs/heads/dev"]' 'del(.bypass_actors)'; do
        live_policy ".enforcement=\"disabled\" | $change"
        run scripts/master-ruleset apply
        assert_failure
        assert_output_contains "Refusing"
        ! grep -q PUT "$STUB_LOG"
    done
}

@test "apply surfaces read and write failures and failed verification" {
    live_policy '.enforcement="disabled"'
    for failure in get put stale; do
        run env FAIL="$failure" scripts/master-ruleset apply
        assert_failure
        assert_output_lacks "Verified"
    done
    assert_output_contains "disabled"
    assert_equal "$(grep -c PUT "$STUB_LOG")" 2
}

@test "apply rejects weakened or malformed local policy before contacting GitHub" {
    for change in '.enforcement="disabled"' '.bypass_actors=[{}]' '.rules += [{"type":"update"}]' \
                  'del(.rules[] | select(.type=="required_signatures"))' \
                  '(.rules[] | select(.type=="pull_request").parameters.allowed_merge_methods)=["merge"]' \
                  '(.rules[] | select(.type=="pull_request").parameters.dismiss_stale_reviews_on_push)=false'; do
        jq "$change" "$REPO_ROOT/$policy" >"$policy"
        run scripts/master-ruleset apply
        assert_failure
        [ ! -s "$STUB_LOG" ]
    done
}
