# Stubs for the gh_* functions of tooling/sweep-issues-to-project.sh.
# Sourced after the script. The script calls them inside $(...), so all state
# lives in files under $FIXTURE:
#   items.txt   "<item id> <content id> <status option or ->" per board item
#   repos.txt   one "owner/name" per line
#   issues/     one file per repo, "<content id> <url>" per open issue
#   add_fail.txt, add_vanish.txt   content ids whose add errors / is lost
#   status_fail.txt   item ids whose Status update errors
#   search.txt  entries the search index wrongly reports as off the board
#   repos_fail   when present, the repo list errors
#   issues_fail.txt   repos whose issue list errors
#   items_fail_at.txt   the n-th board read errors (items_calls.log counts reads)
#   calls.log   one "add ..." or "status ..." line per mutation

gh_project_info() { echo "PROJ FIELD TRIAGE_OPT"; }

gh_project_items() {
  echo read >> "$FIXTURE/items_calls.log"
  if [ "$(awk 'END { print NR }' "$FIXTURE/items_calls.log")" = "$(cat "$FIXTURE/items_fail_at.txt")" ]; then
    return 1
  fi
  cat "$FIXTURE/items.txt"
}

gh_list_repos() {
  [ ! -e "$FIXTURE/repos_fail" ] || return 1
  cat "$FIXTURE/repos.txt"
}

gh_repo_issues() {
  if /usr/bin/grep -qxF "$1" "$FIXTURE/issues_fail.txt"; then return 1; fi
  local f="$FIXTURE/issues/${1//\//__}.txt"
  if [ -f "$f" ]; then cat "$f"; fi
}

# A stale index entry: a regression that trusts the search brings it back.
gh_search_candidates() {
  if [ -f "$FIXTURE/search.txt" ]; then cat "$FIXTURE/search.txt"; fi
}

gh_add_item() {
  local content=$2 item
  echo "add $content" >> "$FIXTURE/calls.log"
  if /usr/bin/grep -qxF "$content" "$FIXTURE/add_fail.txt"; then
    return 1
  fi
  # GitHub returns the existing item when the content is already on the board.
  item=$(awk -v c="$content" '$2 == c { print $1 }' "$FIXTURE/items.txt")
  if [ -n "$item" ]; then
    echo "$item"
    return 0
  fi
  item="PVTI_$content"
  if ! /usr/bin/grep -qxF "$content" "$FIXTURE/add_vanish.txt"; then
    echo "$item $content -" >> "$FIXTURE/items.txt"
  fi
  echo "$item"
}

gh_set_status() {
  local item=$2 option=$4
  echo "status $item $option" >> "$FIXTURE/calls.log"
  if /usr/bin/grep -qxF "$item" "$FIXTURE/status_fail.txt"; then
    return 1
  fi
  awk -v i="$item" -v o="$option" '$1 == i { $3 = o } { print }' \
    "$FIXTURE/items.txt" > "$FIXTURE/items.new"
  mv "$FIXTURE/items.new" "$FIXTURE/items.txt"
}
