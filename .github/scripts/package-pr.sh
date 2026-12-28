#!/usr/bin/env bash
# Opens a package's update pull request and closes stale ones. The packages
# workflow runs it twice, after update-package.sh:
#
#   package-pr.sh plan <package> [latest]
#     With a read-only token: prints propose=true|false and stale=<n> for
#     $GITHUB_OUTPUT. latest is the release update-package.sh moved
#     source.json to, empty when main already has it.
#   package-pr.sh apply <package> [latest] [propose]
#     After a successful build, as the GitHub App whose token is in $GH_TOKEN
#     (slug in $APP_SLUG): with propose=true, commits source.json on
#     chore/update-<package>-<latest>, pushes it and opens a pull request.
#     Either way, closes the package's other open update pull requests.
#
# Only this repository's branches named exactly chore/update-<package>-X.Y.Z
# count: never a fork's, and never orca-otel-exporter's for orca. A version is not
# proposed while its pull request is open, nor after the owner closed it
# unmerged; one the workflow closed, or one merged earlier, can come back, so
# a pulled release moves main down again.
set -euo pipefail

usage="usage: package-pr.sh plan|apply <package> [latest] [propose]"
mode=${1:?$usage}
pkg=${2:?$usage}
version=${3:-}
propose=${4:-false}
: "${GH_TOKEN:?not set}" "${GITHUB_REPOSITORY:?not set}"

case "$pkg" in
  orca)
    name=Orca
    notes=https://github.com/stablyai/orca/releases/tag/v$version
    ;;
  claude-code)
    name="Claude Code"
    notes=https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md
    ;;
  agent-browser)
    name=agent-browser
    notes=https://github.com/vercel-labs/agent-browser/releases/tag/v$version
    ;;
  gcx)
    name=gcx
    notes=https://github.com/grafana/gcx/releases/tag/v$version
    ;;
  orca-otel-exporter)
    name=orca-otel-exporter
    notes=https://github.com/flpdorea/orca-otel-exporter/releases/tag/v$version
    after=", and \`fleet plugins approve\` as each context user"
    ;;
  *) echo "unknown package: $pkg" >&2; exit 2 ;;
esac
branch=chore/update-$pkg-$version
title="chore(nix): update $name to $version"
after=${after:-}
# How the comments the workflow leaves on the pull requests it closes start.
closed_by_workflow='^(Superseded by |Closed: )'

# The package's update pull requests in this repository, in state $1, as a
# JSON array.
updates() {
  gh pr list --repo "$GITHUB_REPOSITORY" --state "$1" --limit 200 \
    --json number,state,headRefName,isCrossRepository,mergedAt,comments |
    jq -c --arg pkg "$pkg" '[.[] | select(.isCrossRepository | not)
      | select(.headRefName | test("^chore/update-" + $pkg + "-[0-9]+\\.[0-9]+\\.[0-9]+$"))]'
}

stale_count() {
  updates open | jq --arg b "$branch" '[.[] | select(.headRefName != $b)] | length'
}

if [ "$mode" = plan ]; then
  propose=false
  if [ -n "$version" ]; then
    blocking=$(updates all | jq --arg b "$branch" --arg re "$closed_by_workflow" '[.[]
      | select(.headRefName == $b)
      | select(.state == "OPEN" or (.mergedAt == null and ([.comments[].body | test($re)] | any | not)))]
      | length')
    if [ "$blocking" = 0 ]; then propose=true; else echo "$pkg $version already has a pull request" >&2; fi
  fi
  echo "propose=$propose"
  echo "stale=$(stale_count)"
  exit 0
fi
[ "$mode" = apply ] || { echo "$usage" >&2; exit 2; }

close_others() {
  updates open | jq -r --arg b "$branch" '.[] | select(.headRefName != $b) | .number' |
    while read -r number; do
      gh pr close "$number" --repo "$GITHUB_REPOSITORY" --delete-branch --comment "$1"
    done
}

if [ "$propose" != true ]; then
  if [ -n "$version" ]; then
    close_others "Closed: $name $version is out."
  else
    close_others "Closed: $name's latest release is the one main already has, so this version was pulled or replaced upstream."
  fi
  exit 0
fi
: "${APP_SLUG:?not set}"

# A branch left by a run that pushed but failed to open the pull request is
# reused rather than pushed again.
remote="https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY.git"
rc=0
git ls-remote --exit-code "$remote" "refs/heads/$branch" >/dev/null || rc=$?
case $rc in
  0) echo "$branch exists, opening its pull request" ;;
  2)
    bot="${APP_SLUG}[bot]"
    git config user.name "$bot"
    git config user.email "$(gh api "users/$bot" --jq .id)+$bot@users.noreply.github.com"
    git switch -c "$branch"
    git add "pkgs/$pkg/source.json"
    git commit -m "$title"
    git push "$remote" "$branch"
    ;;
  *) echo "could not list $branch" >&2; exit 1 ;;
esac

body="## What

Moves $name in \`pkgs/$pkg/source.json\` to $version. Release notes: $notes

## Why

A new upstream release. This pull request was opened by the packages workflow, which checks for new releases once a day.

## Testing

The workflow built \`.#$pkg\` with the new hashes, which runs its version check, and evaluated the \`ci\` configuration. Merge it, then run \`fleet rebuild\`$after."
url=$(gh pr create --base main --head "$branch" --title "$title" --body "$body")
echo "opened $url"
gh pr edit "$url" --add-assignee "${GITHUB_REPOSITORY%%/*}" ||
  echo "could not assign $url" >&2

close_others "Superseded by $url."
