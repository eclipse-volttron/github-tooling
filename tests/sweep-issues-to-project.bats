#!/usr/bin/env bats
# The sweep runs against stubbed gh_* functions only; nothing here reaches GitHub.

setup() {
  FIXTURE="$BATS_TEST_TMPDIR/fixture"
  mkdir -p "$FIXTURE/issues"
  : > "$FIXTURE/items.txt"
  : > "$FIXTURE/repos.txt"
  : > "$FIXTURE/add_fail.txt"
  : > "$FIXTURE/add_vanish.txt"
  : > "$FIXTURE/status_fail.txt"
  : > "$FIXTURE/calls.log"
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SWEEP_SCRIPT="${SWEEP_SCRIPT:-$ROOT/tooling/sweep-issues-to-project.sh}"
  STUBS="${SWEEP_STUBS:-$BATS_TEST_DIRNAME/stubs.bash}"
  export FIXTURE SWEEP_SCRIPT STUBS
  export ORG=test-org PROJECT_NUMBER=15
}

# repo_with_issues <owner/name> <content id> <url> [<content id> <url> ...]
repo_with_issues() {
  local repo=$1
  shift
  echo "$repo" >> "$FIXTURE/repos.txt"
  : > "$FIXTURE/issues/${repo//\//__}.txt"
  while [ "$#" -gt 0 ]; do
    echo "$1 $2" >> "$FIXTURE/issues/${repo//\//__}.txt"
    shift 2
  done
}

run_sweep() {
  run bash -c 'source "$SWEEP_SCRIPT"; source "$STUBS"; main'
}

@test "adds a missing issue and sets it to Triage" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1 I_2 https://x/a/issues/2
  echo "PVTI_old I_1 OPT_NEW" > "$FIXTURE/items.txt"
  run_sweep
  [ "$status" -eq 0 ]
  [[ "$output" == *"Added https://x/a/issues/2"* ]]
  [[ "$output" != *"Added https://x/a/issues/1"* ]]
  [ "$(cat "$FIXTURE/calls.log")" = $'add I_2\nstatus PVTI_I_2 TRIAGE_OPT' ]
  [ "$(/usr/bin/grep -c . "$FIXTURE/items.txt")" -eq 2 ]
  /usr/bin/grep -qx 'PVTI_I_2 I_2 TRIAGE_OPT' "$FIXTURE/items.txt"
  /usr/bin/grep -qx 'PVTI_old I_1 OPT_NEW' "$FIXTURE/items.txt"
}

@test "a failed add fails the run and lists its URL" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1 I_2 https://x/a/issues/2
  echo "I_1" > "$FIXTURE/add_fail.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"https://x/a/issues/1"* ]]
  [[ "$output" != *"Added https://x/a/issues/1"* ]]
  [[ "$output" == *"Added https://x/a/issues/2"* ]]
  /usr/bin/grep -qx 'PVTI_I_2 I_2 TRIAGE_OPT' "$FIXTURE/items.txt"
}

@test "a stale search hit for an issue already on the board is not added" {
  repo_with_issues test-org/a I_188 https://x/a/issues/188
  echo "PVTI_188 I_188 OPT_DONE" > "$FIXTURE/items.txt"
  echo "I_188 https://x/a/issues/188" > "$FIXTURE/search.txt"
  run_sweep
  [ "$status" -eq 0 ]
  [[ "$output" != *"Added"* ]]
  [ ! -s "$FIXTURE/calls.log" ]
  [ "$(cat "$FIXTURE/items.txt")" = "PVTI_188 I_188 OPT_DONE" ]
}

@test "an item with no Status is set to Triage and others keep theirs" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1 I_2 https://x/a/issues/2
  printf '%s\n' "PVTI_1 I_1 -" "PVTI_2 I_2 OPT_DONE" > "$FIXTURE/items.txt"
  run_sweep
  [ "$status" -eq 0 ]
  [[ "$output" != *"Added"* ]]
  [ "$(cat "$FIXTURE/calls.log")" = "status PVTI_1 TRIAGE_OPT" ]
  [ "$(cat "$FIXTURE/items.txt")" = $'PVTI_1 I_1 TRIAGE_OPT\nPVTI_2 I_2 OPT_DONE' ]
}

@test "a board item whose issue is not in any open list still gets Triage" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  printf '%s\n' "PVTI_1 I_1 OPT_DONE" "PVTI_9 I_9 -" > "$FIXTURE/items.txt"
  run_sweep
  [ "$status" -eq 0 ]
  /usr/bin/grep -qx 'PVTI_9 I_9 TRIAGE_OPT' "$FIXTURE/items.txt"
  /usr/bin/grep -qx 'PVTI_1 I_1 OPT_DONE' "$FIXTURE/items.txt"
}

@test "an add that returns but leaves the issue off the board fails and lists it" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  echo "I_1" > "$FIXTURE/add_vanish.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"Not on board: https://x/a/issues/1"* ]]
}

@test "a failed Triage update fails the run" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  echo "PVTI_I_1" > "$FIXTURE/status_fail.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"PVTI_I_1"* ]]
}

@test "no repositories fails closed" {
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"no repositories"* ]]
}

@test "missing ORG fails with a message" {
  unset ORG
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"ORG is required"* ]]
}
