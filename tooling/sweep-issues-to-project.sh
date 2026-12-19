#!/usr/bin/env bash
# Puts every open issue of every non-archived org repository on the org
# project and gives every item without a Status the Triage status.
# Needs ORG and PROJECT_NUMBER in the environment and a GH_TOKEN with 'project'
# (read/write) and 'repo' (read) on the org.
set -euo pipefail

STATUS_FIELD=Status
TRIAGE_OPTION=Triage

# Prints "<project id> <status field id> <Triage option id>"; "-" marks a part
# the project lacks.
gh_project_info() {
  local query
  query=$(cat <<'GQL'
query($org: String!, $number: Int!, $field: String!) {
  organization(login: $org) {
    projectV2(number: $number) {
      id
      field(name: $field) {
        ... on ProjectV2SingleSelectField { id options { id name } }
      }
    }
  }
}
GQL
  )
  gh api graphql -f org="$ORG" -F number="$PROJECT_NUMBER" -f field="$STATUS_FIELD" \
    -f query="$query" |
    jq -r --arg opt "$TRIAGE_OPTION" \
      '.data.organization.projectV2 as $p
       | "\($p.id // "-") \($p.field.id // "-") \(first($p.field.options[]? | select(.name == $opt) | .id) // "-")"'
}

# Prints "<item id> <content id> <status option id> <url>" per item; "-" marks
# an unset Status and, for a draft or redacted item, a missing content id or url.
gh_project_items() {
  local query
  query=$(cat <<'GQL'
query($org: String!, $number: Int!, $field: String!, $endCursor: String) {
  organization(login: $org) {
    projectV2(number: $number) {
      items(first: 100, after: $endCursor) {
        nodes {
          id
          content { ... on Issue { id url } ... on PullRequest { id url } }
          status: fieldValueByName(name: $field) {
            ... on ProjectV2ItemFieldSingleSelectValue { optionId }
          }
        }
        pageInfo { hasNextPage endCursor }
      }
    }
  }
}
GQL
  )
  gh api graphql --paginate -f org="$ORG" -F number="$PROJECT_NUMBER" -f field="$STATUS_FIELD" \
    -f query="$query" \
    --jq '.data.organization.projectV2.items.nodes[]
          | "\(.id) \(.content.id // "-") \(.status.optionId // "-") \(.content.url // "-")"'
}

# Prints "owner/name" per non-archived repository that has issues enabled.
gh_list_repos() {
  gh api --paginate "orgs/$ORG/repos?type=all&per_page=100" \
    --jq '.[] | select((.archived | not) and .has_issues) | .full_name'
}

# Prints "<content id> <url>" per open issue; pull requests are filtered out.
gh_repo_issues() {
  gh api --paginate "repos/$1/issues?state=open&per_page=100" \
    --jq '.[] | select(has("pull_request") | not) | "\(.node_id) \(.html_url)"'
}

# Prints the item id. GitHub returns the existing item for content already on the project.
gh_add_item() {
  local query
  query=$(cat <<'GQL'
mutation($p: ID!, $c: ID!) {
  addProjectV2ItemById(input: {projectId: $p, contentId: $c}) { item { id } }
}
GQL
  )
  gh api graphql -f p="$1" -f c="$2" -f query="$query" --jq .data.addProjectV2ItemById.item.id
}

# gh_set_status <project id> <item id> <field id> <option id>
gh_set_status() {
  local query
  query=$(cat <<'GQL'
mutation($p: ID!, $i: ID!, $f: ID!, $o: String!) {
  updateProjectV2ItemFieldValue(input: {
    projectId: $p, itemId: $i, fieldId: $f, value: {singleSelectOptionId: $o}
  }) { projectV2Item { id } }
}
GQL
  )
  gh api graphql -f p="$1" -f i="$2" -f f="$3" -f o="$4" -f query="$query" > /dev/null
}

die() {
  echo "::error::$*" >&2
  exit 1
}

# Reads the board into $items and indexes the content ids on it into on_board.
# Drafts have no content id, so they are never "on board" for issue matching.
# Uses main's locals.
load_board() {
  local item id status url
  items=$(gh_project_items) || die "cannot list items of project $PROJECT_NUMBER"
  on_board=()
  while read -r item id status url; do
    [ -n "$item" ] || continue
    [ "$id" = "-" ] || on_board[$id]=$item
  done <<< "$items"
}

# Prints an error annotation and records the failure for the summary and exit
# status. Uses main's $failed.
fail() {
  echo "::error::$*"
  failed+=("$*")
}

main() {
  : "${ORG:?ORG is required}"
  : "${PROJECT_NUMBER:?PROJECT_NUMBER is required}"
  local info project_id field_id triage_id
  local items repos repo issues id url item status where
  local -A on_board=() open_url=()
  local -a open_order=() failed=()
  local added=0 triaged=0

  info=$(gh_project_info) || die "cannot read project $PROJECT_NUMBER"
  read -r project_id field_id triage_id <<< "$info"
  [ -n "$triage_id" ] || die "cannot read project $PROJECT_NUMBER"
  [ "$project_id" != "-" ] || die "project $PROJECT_NUMBER not found in $ORG"
  [ "$field_id" != "-" ] || die "project $PROJECT_NUMBER has no $STATUS_FIELD field"
  [ "$triage_id" != "-" ] || die "project $PROJECT_NUMBER has no $TRIAGE_OPTION option in its $STATUS_FIELD field"

  load_board

  repos=$(gh_list_repos) || die "cannot list repositories of $ORG"
  [ -n "$repos" ] || die "no repositories returned for $ORG"
  while read -r repo; do
    [ -n "$repo" ] || continue
    issues=$(gh_repo_issues "$repo") || die "cannot list open issues of $repo"
    while read -r id url; do
      [ -n "$id" ] || continue
      open_url[$id]=$url
      open_order+=("$id")
    done <<< "$issues"
  done <<< "$repos"

  for id in "${open_order[@]+"${open_order[@]}"}"; do
    [ -z "${on_board[$id]:-}" ] || continue
    url=${open_url[$id]}
    if gh_add_item "$project_id" "$id" > /dev/null; then
      echo "Added $url"
      added=$((added + 1))
    else
      fail "Failed to add $url"
    fi
  done

  # Re-read the board: it is the one source for both the Status gaps and the
  # final check that every open issue is on it.
  load_board
  while read -r item id status url; do
    [ -n "$item" ] && [ "$status" = "-" ] || continue
    if gh_set_status "$project_id" "$item" "$field_id" "$triage_id"; then
      triaged=$((triaged + 1))
    else
      where="item $item"
      [ -z "$url" ] || [ "$url" = "-" ] || where=$url
      fail "Failed to set $TRIAGE_OPTION on $where"
    fi
  done <<< "$items"

  for id in "${open_order[@]+"${open_order[@]}"}"; do
    [ -z "${on_board[$id]:-}" ] || continue
    fail "Not on board: ${open_url[$id]}"
  done

  echo "Summary: $added added, $triaged set to $TRIAGE_OPTION, ${#failed[@]} failed."
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "Summary: $added added, $triaged set to $TRIAGE_OPTION."
      printf '%s\n' "${failed[@]+"${failed[@]}"}"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  [ "${#failed[@]}" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
