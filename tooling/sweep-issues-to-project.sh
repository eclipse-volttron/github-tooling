#!/usr/bin/env bash
# Adds every open issue in the org that is not yet on the org project.
# Needs ORG and PROJECT_NUMBER in the environment and a GH_TOKEN with 'project'
# (read/write) and 'repo' (read) on the org.
set -euo pipefail

gh_project_id() {
  gh project view "$PROJECT_NUMBER" --owner "$ORG" --format json --jq .id
}

# Prints "<content id> <url>" per open issue the search says is off the project.
gh_search_candidates() {
  local q="org:$ORG is:issue is:open archived:false -project:$ORG/$PROJECT_NUMBER" query
  query=$(cat <<'GQL'
query($q: String!, $endCursor: String) {
  search(query: $q, type: ISSUE, first: 100, after: $endCursor) {
    nodes { ... on Issue { id url } }
    pageInfo { hasNextPage endCursor }
  }
}
GQL
  )
  gh api graphql --paginate -f q="$q" -f query="$query" --jq '.data.search.nodes[] | "\(.id) \(.url)"'
}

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

main() {
  : "${ORG:?ORG is required}"
  : "${PROJECT_NUMBER:?PROJECT_NUMBER is required}"
  local project_id ids id url added=0
  project_id=$(gh_project_id)
  ids=$(gh_search_candidates)
  if [ -z "$ids" ]; then
    echo "Nothing to add."
    return 0
  fi
  while read -r id url; do
    gh_add_item "$project_id" "$id" > /dev/null || { echo "::warning::Failed to add $url"; continue; }
    echo "Added $url"
    added=$((added + 1))
  done <<< "$ids"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "Added $added issue(s)." >> "$GITHUB_STEP_SUMMARY"
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
