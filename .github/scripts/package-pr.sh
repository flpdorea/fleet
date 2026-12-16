#!/usr/bin/env bash
# Commits the updated pkgs/<package>/source.json on a new branch, pushes it
# and opens a pull request, as the GitHub App whose token is in $GH_TOKEN
# (slug in $APP_SLUG). Open update pull requests for older versions of the
# same package are closed in favor of the new one. Run by the packages
# workflow after update-package.sh and a successful build.
set -euo pipefail

pkg=${1:?usage: package-pr.sh <package> <version>}
version=${2:?usage: package-pr.sh <package> <version>}
: "${GH_TOKEN:?not set}" "${APP_SLUG:?not set}" "${GITHUB_REPOSITORY:?not set}"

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
  *) echo "unknown package: $pkg" >&2; exit 2 ;;
esac
prefix=chore/update-$pkg-
branch=$prefix$version
title="chore(nix): update $name to $version"

bot="${APP_SLUG}[bot]"
git config user.name "$bot"
git config user.email "$(gh api "users/$bot" --jq .id)+$bot@users.noreply.github.com"
git switch -c "$branch"
git add "pkgs/$pkg/source.json"
git commit -m "$title"
git push "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY.git" "$branch"

body="## What

Moves $name in \`pkgs/$pkg/source.json\` to $version. Release notes: $notes

## Why

A new upstream release. This pull request was opened by the packages workflow, which checks for new releases every six hours.

## Testing

The workflow built \`.#$pkg\` with the new hashes, which runs its version check, and evaluated the \`ci\` configuration. Merge it, then run \`fleet rebuild\`."
url=$(gh pr create --base main --head "$branch" --title "$title" --body "$body")
echo "opened $url"
gh pr edit "$url" --add-assignee "${GITHUB_REPOSITORY%%/*}" ||
  echo "could not assign $url" >&2

gh pr list --state open --json number,headRefName \
  --jq ".[] | select(.headRefName | startswith(\"$prefix\")) | select(.headRefName != \"$branch\") | .number" |
  while read -r number; do
    gh pr close "$number" --delete-branch --comment "Superseded by $url."
  done
