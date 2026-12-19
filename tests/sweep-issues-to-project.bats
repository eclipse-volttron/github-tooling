#!/usr/bin/env bats
# Most tests stub the gh_* functions (tests/stubs.bash). The "real gh bodies"
# tests run the script's own gh_* functions against tests/fake-gh. Nothing here
# reaches GitHub: a fake gh is always first on PATH and setup refuses to run
# otherwise.

setup() {
  FIXTURE="$BATS_TEST_TMPDIR/fixture"
  mkdir -p "$FIXTURE/issues"
  : > "$FIXTURE/items.txt"
  : > "$FIXTURE/repos.txt"
  : > "$FIXTURE/add_fail.txt"
  : > "$FIXTURE/add_vanish.txt"
  : > "$FIXTURE/status_fail.txt"
  : > "$FIXTURE/issues_fail.txt"
  : > "$FIXTURE/items_fail_at.txt"
  : > "$FIXTURE/items_calls.log"
  : > "$FIXTURE/calls.log"
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SWEEP_SCRIPT="${SWEEP_SCRIPT:-$ROOT/tooling/sweep-issues-to-project.sh}"
  STUBS="${SWEEP_STUBS:-$BATS_TEST_DIRNAME/stubs.bash}"
  export FIXTURE SWEEP_SCRIPT STUBS
  export ORG=test-org PROJECT_NUMBER=15

  GHFIX="$BATS_TEST_TMPDIR/ghfix"
  mkdir -p "$GHFIX" "$BATS_TEST_TMPDIR/bin"
  ln -s "$BATS_TEST_DIRNAME/fake-gh" "$BATS_TEST_TMPDIR/bin/gh"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  [ "$(command -v gh)" = "$BATS_TEST_TMPDIR/bin/gh" ] || {
    echo "setup: the real gh is reachable; refusing to run" >&2
    return 1
  }
  export GHFIX PATH
}

# fixture <name> <json>: one recorded gh response, e.g. fixture repos.1 '[...]'
fixture() {
  printf '%s\n' "$2" > "$GHFIX/$1.json"
}

run_real() {
  run bash -c 'source "$SWEEP_SCRIPT"; main'
}

# The mutations the sweep made through the fake gh, in order.
mutations() {
  /usr/bin/grep -E '^(add|status) ' "$GHFIX/gh.log"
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

@test "real gh bodies: paginate, skip archived and issues-disabled repos, drop pull requests" {
  fixture info.1 '{"data":{"organization":{"projectV2":{"id":"PROJ","field":{"id":"FLD","options":[{"id":"OPT_TODO","name":"Todo"},{"id":"OPT_TRIAGE","name":"Triage"}]}}}}}'
  fixture repos.1 '[{"full_name":"test-org/a","archived":false,"has_issues":true},{"full_name":"test-org/old","archived":true,"has_issues":true},{"full_name":"test-org/noissues","archived":false,"has_issues":false}]'
  fixture repos.2 '[{"full_name":"test-org/b","archived":false,"has_issues":true}]'
  fixture issues__test-org__a.1 '[{"node_id":"I_A1","html_url":"https://x/a/1"},{"node_id":"I_A3","html_url":"https://x/a/3"},{"node_id":"PR_X","html_url":"https://x/a/pull/9","pull_request":{}}]'
  fixture issues__test-org__a.2 '[{"node_id":"I_A2","html_url":"https://x/a/2"}]'
  fixture issues__test-org__b.1 '[{"node_id":"I_B1","html_url":"https://x/b/1"}]'
  fixture items.1 '{"data":{"organization":{"projectV2":{"items":{"nodes":[{"id":"PVTI_A1","content":{"id":"I_A1","url":"https://x/a/1"},"status":{"optionId":"OPT_TODO"}}]}}}}}'
  fixture items.2 '{"data":{"organization":{"projectV2":{"items":{"nodes":[{"id":"PVTI_A3","content":{"id":"I_A3","url":"https://x/a/3"},"status":null}]}}}}}'
  fixture items_after.1 '{"data":{"organization":{"projectV2":{"items":{"nodes":[{"id":"PVTI_A1","content":{"id":"I_A1","url":"https://x/a/1"},"status":{"optionId":"OPT_TODO"}}]}}}}}'
  fixture items_after.2 '{"data":{"organization":{"projectV2":{"items":{"nodes":[{"id":"PVTI_A3","content":{"id":"I_A3","url":"https://x/a/3"},"status":null},{"id":"PVTI_A2","content":{"id":"I_A2","url":"https://x/a/2"},"status":null},{"id":"PVTI_B1","content":{"id":"I_B1","url":"https://x/b/1"},"status":null}]}}}}}'
  fixture add.1 '{"data":{"addProjectV2ItemById":{"item":{"id":"PVTI_NEW"}}}}'
  fixture status.1 '{"data":{}}'
  run_real
  [ "$status" -eq 0 ]
  [[ "$output" == *"Summary: 2 added, 3 set to Triage, 0 failed."* ]]
  [ "$(mutations)" = "add p=PROJ c=I_A2
add p=PROJ c=I_B1
status p=PROJ i=PVTI_A3 f=FLD o=OPT_TRIAGE
status p=PROJ i=PVTI_A2 f=FLD o=OPT_TRIAGE
status p=PROJ i=PVTI_B1 f=FLD o=OPT_TRIAGE" ]
  /usr/bin/grep -qx 'info org=test-org number=15 field=Status' "$GHFIX/gh.log"
}

@test "the fake gh is first on PATH and fails an unfixtured call" {
  [ "$(command -v gh)" = "$BATS_TEST_TMPDIR/bin/gh" ]
  run gh api graphql -f query='query { viewer { login } }'
  [ "$status" -eq 97 ]
  [[ "$output" == *"no fixture"* ]]
}

@test "real gh bodies: draft and redacted items with no Status get Triage, others keep theirs" {
  fixture info.1 '{"data":{"organization":{"projectV2":{"id":"PROJ","field":{"id":"FLD","options":[{"id":"OPT_TRIAGE","name":"Triage"}]}}}}}'
  fixture repos.1 '[{"full_name":"test-org/a","archived":false,"has_issues":true}]'
  fixture issues__test-org__a.1 '[{"node_id":"I_1","html_url":"https://x/a/1"}]'
  fixture items.1 '{"data":{"organization":{"projectV2":{"items":{"nodes":[{"id":"PVTI_1","content":{"id":"I_1","url":"https://x/a/1"},"status":{"optionId":"OPT_DONE"}},{"id":"PVTI_D","content":{},"status":null},{"id":"PVTI_R","content":null,"status":null},{"id":"PVTI_D2","content":{},"status":{"optionId":"OPT_DONE"}}]}}}}}'
  fixture status.1 '{"data":{}}'
  run_real
  [ "$status" -eq 0 ]
  [[ "$output" == *"Summary: 0 added, 2 set to Triage, 0 failed."* ]]
  [ "$(mutations)" = "status p=PROJ i=PVTI_D f=FLD o=OPT_TRIAGE
status p=PROJ i=PVTI_R f=FLD o=OPT_TRIAGE" ]
}

@test "a failed repo list fails the run before any add" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  : > "$FIXTURE/repos_fail"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot list repositories of test-org"* ]]
  [ ! -s "$FIXTURE/calls.log" ]
}

@test "a failed issue list of one repo fails the run before any add" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  repo_with_issues test-org/b I_2 https://x/b/issues/2
  echo test-org/b > "$FIXTURE/issues_fail.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot list open issues of test-org/b"* ]]
  [ ! -s "$FIXTURE/calls.log" ]
}

@test "a failed first board read fails the run before any add" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  echo 1 > "$FIXTURE/items_fail_at.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot list items of project 15"* ]]
  [ ! -s "$FIXTURE/calls.log" ]
}

@test "a failed second board read fails the run without claiming issues are missing" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  echo 2 > "$FIXTURE/items_fail_at.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot list items of project 15"* ]]
  [[ "$output" != *"Not on board"* ]]
}

@test "a failed add is in the failure list and the summary count" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1 I_2 https://x/a/issues/2
  echo "I_1" > "$FIXTURE/add_fail.txt"
  GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md"
  export GITHUB_STEP_SUMMARY
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"Summary: 1 added, 1 set to Triage, 2 failed."* ]]
  /usr/bin/grep -qx 'Failed to add https://x/a/issues/1' "$GITHUB_STEP_SUMMARY"
  /usr/bin/grep -qx 'Not on board: https://x/a/issues/1' "$GITHUB_STEP_SUMMARY"
}

@test "a failed Triage update names the issue URL when the item has one" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  echo "PVTI_1 I_1 - https://x/a/issues/1" > "$FIXTURE/items.txt"
  echo "PVTI_1" > "$FIXTURE/status_fail.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"Failed to set Triage on https://x/a/issues/1"* ]]
}

@test "a failed Triage update names the item id for a draft" {
  repo_with_issues test-org/a I_1 https://x/a/issues/1
  printf '%s\n' "PVTI_1 I_1 OPT_DONE https://x/a/issues/1" "PVTI_D - - -" > "$FIXTURE/items.txt"
  echo "PVTI_D" > "$FIXTURE/status_fail.txt"
  run_sweep
  [ "$status" -ne 0 ]
  [[ "$output" == *"Failed to set Triage on item PVTI_D"* ]]
}

@test "real gh bodies: a failed Triage update prints the URL the board read returned" {
  fixture info.1 '{"data":{"organization":{"projectV2":{"id":"PROJ","field":{"id":"FLD","options":[{"id":"OPT_TRIAGE","name":"Triage"}]}}}}}'
  fixture repos.1 '[{"full_name":"test-org/a","archived":false,"has_issues":true}]'
  fixture issues__test-org__a.1 '[{"node_id":"I_1","html_url":"https://x/a/1"}]'
  fixture items.1 '{"data":{"organization":{"projectV2":{"items":{"nodes":[{"id":"PVTI_1","content":{"id":"I_1","url":"https://x/a/1"},"status":null}]}}}}}'
  : > "$GHFIX/status.fail"
  run_real
  [ "$status" -ne 0 ]
  [[ "$output" == *"Failed to set Triage on https://x/a/1"* ]]
}

@test "a project with no Status field fails naming the field" {
  fixture info.1 '{"data":{"organization":{"projectV2":{"id":"PROJ","field":null}}}}'
  run_real
  [ "$status" -ne 0 ]
  [[ "$output" == *"project 15 has no Status field"* ]]
}

@test "a Status field with no Triage option fails naming the option" {
  fixture info.1 '{"data":{"organization":{"projectV2":{"id":"PROJ","field":{"id":"FLD","options":[{"id":"OPT_TODO","name":"Todo"}]}}}}}'
  run_real
  [ "$status" -ne 0 ]
  [[ "$output" == *"project 15 has no Triage option"* ]]
}

@test "the workflow pins checkout by SHA and drops its credentials" {
  local wf="$ROOT/.github/workflows/add-issues-to-project.yml"
  /usr/bin/grep -qE '^ +- uses: actions/checkout@[0-9a-f]{40} # v4\.2\.2$' "$wf"
  /usr/bin/grep -qE '^ +persist-credentials: false$' "$wf"
}
