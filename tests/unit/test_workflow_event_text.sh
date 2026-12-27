#!/bin/bash
# ABOUTME: Tests that workflows never insert event text (PR titles, commit messages) into shell code
# ABOUTME: Runs the two checks that read such text with a hostile value, in a temporary directory
# shellcheck disable=SC2319,SC2016  # `report $?` deliberately reports the check above it; hostile text is literal

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/.github/workflows"

TESTS_RUN=0
TESTS_FAILED=0

# report <exit-code> <name> [detail]
report() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ $1 -eq 0 ]]; then
        echo "  ✓ $2"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        echo "  ✗ $2"
        [[ -n "${3:-}" ]] && echo "    $3"
    fi
}

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

# The body of the first `run: |` block in a workflow
run_block() {
    awk '
        in_run && /[^ ]/ { match($0, /^ */); if (RLENGTH <= indent) exit }
        in_run { print; next }
        /^ *run: \|/ { match($0, /^ */); indent = RLENGTH; in_run = 1 }
    ' "$1"
}

# run_check <workflow> <expression> <variable> <value>: runs the block as
# GitHub does, with the expression replaced in the script text and the value
# in the environment
run_check() {
    local script
    script=$(run_block "$WORKFLOWS/$1")
    script=${script//"\${{ $2 }}"/"$4"}
    [[ -n $script ]] || return 99
    (cd "$WORK_DIR" && env "$3=$4" bash -e -c "$script") 2>&1
}

TITLE_EXPR="github.event.pull_request.title"
MESSAGE_EXPR="github.event.head_commit.message"

test_event_text_is_not_run() {
    local out hostile='fix: x $(touch ran) `touch ran` "; touch ran; " (#1)'
    out=$(run_check pr-title-check.yml "$TITLE_EXPR" TITLE "$hostile")
    [[ ! -e $WORK_DIR/ran && $out == *"$hostile"* ]]
    report $? "a command in a PR title is not run" "$out"
    rm -f "$WORK_DIR/ran"
    out=$(run_check protect-master.yml "$MESSAGE_EXPR" COMMIT_MSG "$hostile")
    [[ ! -e $WORK_DIR/ran && $out == *"PR merge detected"* ]]
    report $? "a command in a commit message is not run" "$out"
    rm -f "$WORK_DIR/ran"
}

test_checks_still_decide() {
    run_check pr-title-check.yml "$TITLE_EXPR" TITLE "feat(vpn): add retry" > /dev/null
    report $? "a valid PR title passes"
    run_check pr-title-check.yml "$TITLE_EXPR" TITLE "Add retry" > /dev/null
    [[ $? -eq 1 ]]
    report $? "an invalid PR title fails"
    run_check protect-master.yml "$MESSAGE_EXPR" COMMIT_MSG $'fix: x (#12)\n\n* body' > /dev/null
    report $? "a squash merge passes"
    run_check protect-master.yml "$MESSAGE_EXPR" COMMIT_MSG "fix: x" > /dev/null
    [[ $? -eq 1 ]]
    report $? "a direct push fails"
}

# Such text may only appear as an environment variable (`NAME: ${{ … }}`)
test_event_text_only_in_env() {
    local found
    found=$(grep -nE '\$\{\{[^}]*github\.(event\b|head_ref|ref_name)' "$WORKFLOWS"/*.y*ml |
        grep -vE ':[0-9]+: +[A-Z_]+: \$\{\{[^}]*\}\}$')
    [[ -z $found ]]
    report $? "workflows use event text only through env" "$found"
}

# run_check sets the variables itself, so check that the workflows do too
test_workflows_set_the_variables() {
    grep -qF "TITLE: \${{ $TITLE_EXPR }}" "$WORKFLOWS/pr-title-check.yml"
    report $? "pr-title-check.yml sets TITLE"
    grep -qF "COMMIT_MSG: \${{ $MESSAGE_EXPR }}" "$WORKFLOWS/protect-master.yml"
    report $? "protect-master.yml sets COMMIT_MSG"
}

echo "Workflow event text"
test_event_text_is_not_run
test_checks_still_decide
test_event_text_only_in_env
test_workflows_set_the_variables

echo "Results: $((TESTS_RUN - TESTS_FAILED))/$TESTS_RUN passed"
[[ $TESTS_FAILED -eq 0 ]]
