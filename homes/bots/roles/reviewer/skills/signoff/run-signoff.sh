#!/usr/bin/env bash
# Runs a project's own checks on a clean copy of one pushed commit, then
# signs the commit off on GitHub, or marks it failed, with gh-signoff
# (https://github.com/basecamp/gh-signoff).
#
#   run-signoff.sh <owner/repo> <sha>
#
# The crew plan names the checks, "signoff": a script next to the plan, in
# ~/.config/fleet/crews/<owner>/<repo>, so no pull request can change it. The first word of the last
# line says what happened, and the exit code goes with it:
#   0 SIGNED
#   1 FAILED  the checks failed and the commit is marked so
#   2         usage error
#   3 NONE    the project has no sign-off script
#   4 UPDATE  not run, the commit is behind the default branch
#   5 ERROR   not run, or its result could not be posted: nothing was signed
set -euo pipefail

error() { echo "ERROR: $*"; exit 5; }
usage() { echo "usage: run-signoff.sh <owner/repo> <sha>" >&2; exit 2; }
trap 'echo "ERROR: could not go on (line $LINENO)"; exit 5' ERR

[ $# = 2 ] || usage
repo=$1 sha=$2
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ && $sha =~ ^[0-9a-f]{40}$ ]] || usage

cache=${XDG_CACHE_HOME:-$HOME/.cache}/fleet-signoff
mkdir -p "$cache/logs"
find "$cache/logs" -type f -mtime +30 -delete

crew=$HOME/.config/fleet/crews/${repo,,}
plan=$(cat "$crew/crew.json" 2>/dev/null) || error "there is no crew plan in $crew"
script=$(jq -r '.signoff // empty' <<<"$plan")
[ -n "$script" ] || { echo "NONE: the crew plan names no sign-off script"; exit 3; }
[[ $script =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]] || error "the sign-off script must be a file next to the crew plan, not '$script'"
[ -f "$crew/$script" ] && [ -x "$crew/$script" ] || error "$crew/$script is missing or not executable"

# Read first, then searched: grep -q stops at the first match, and a gh that is
# still writing then dies, which pipefail turns into a failure.
extensions=$(gh extension list) || error "gh could not list its extensions"
grep -q 'gh signoff' <<<"$extensions" || error "the gh-signoff extension is not installed"
default=$(gh api "repos/$repo" --jq .default_branch)

# GitHub's own checks run on the branch merged with its base. These run on
# the commit alone, so it must already contain the base.
behind=$(gh api "repos/$repo/compare/$default...$sha" --jq .behind_by) || error "GitHub does not know commit $sha"
[ "$behind" = 0 ] || { echo "UPDATE: the commit is $behind commits behind $default"; exit 4; }

# One run at a time per user: projects' checks may share ports and services.
exec 9>"$cache/lock"
echo "waiting for any other sign-off to finish"
flock 9
# Nothing else runs now, so copies left here belong to runs that were killed.
chmod -R u+w "$cache"/run.* 2>/dev/null || true
rm -rf "$cache"/run.*

free=$(df --output=avail -BM "$cache" | tail -1 | tr -dc 0-9)
[ "$free" -ge "${SIGNOFF_MIN_FREE_MB:-3000}" ] || error "only $free MB free on the disk"

work=$(mktemp -d "$cache/run.XXXXXX")
cleanup() {
  rm -rf "$work" 2>/dev/null || { chmod -R u+w "$work"; rm -rf "$work"; } 2>/dev/null || echo "could not remove $work" >&2
}
trap cleanup EXIT
checks=
stop() {
  if [ -n "$checks" ]; then
    kill "$checks" 2>/dev/null || true
    wait "$checks" 2>/dev/null || true
  fi
  echo "ERROR: stopped before the checks ended"
  exit 5
}
trap stop INT TERM HUP

# The checks get a copy of their own, so nothing they do to it can change
# which commit or repository is signed.
gh repo clone "$repo" "$work/source" -- --quiet
git -C "$work/source" cat-file -e "$sha^{commit}" 2>/dev/null || error "commit $sha is not on a branch of $repo"
git clone --quiet --no-checkout "$work/source" "$work/copy"
git -C "$work/copy" remote set-url origin "https://github.com/$repo.git"
git -C "$work/copy" checkout --quiet --detach "$sha"

# A clean environment too: only what a login would set, plus CI=true.
keep=()
for var in HOME USER LOGNAME SHELL PATH LANG LC_ALL XDG_RUNTIME_DIR DOCKER_HOST NIX_PATH NIX_LD NIX_LD_LIBRARY_PATH SSL_CERT_FILE NIX_SSL_CERT_FILE; do
  [ -z "${!var:-}" ] || keep+=("$var=${!var}")
done
mkdir "$work/tmp"
log=$cache/logs/${repo//\//-}-${sha:0:12}-$(date +%Y%m%dT%H%M%S).log
echo "running $script on $repo@${sha:0:12}, log in $log"
limit=${SIGNOFF_TIMEOUT:-5400} started=$SECONDS status=0
# timeout keeps the lock open, and the checks don't: if this script is
# killed, the next run still waits for the checks to end, but not for a
# process they left behind.
(
  cd "$work/copy"
  # shellcheck disable=SC2016 # expanded by the inner shell
  exec timeout --kill-after=60 "$limit" bash -c 'exec 9>&-; exec "$@"' - \
    env -i "${keep[@]}" CI=true TMPDIR="$work/tmp" MISE_TRUSTED_CONFIG_PATHS="$work/copy" "$crew/$script"
) >"$log" 2>&1 </dev/null &
checks=$!
wait "$checks" || status=$?
checks=
# The result is known: a signal must not stop it from being posted.
trap '' INT TERM HUP
took=$(((SECONDS - started + 59) / 60))

# In a fork, gh would otherwise pick the parent repository.
cd "$work/source"
export GH_REPO=$repo
if [ "$status" = 0 ]; then
  gh signoff create --commit "$sha" || error "the checks passed, but the sign-off could not be posted"
  echo "SIGNED: $repo@$sha, $script passed in $took min"
else
  why="exit code $status"
  [ $((SECONDS - started)) -lt "$limit" ] || why="stopped after $((limit / 60)) min"
  tail -n 40 "$log"
  gh signoff fail --commit "$sha" --description "$script failed: $why" || error "the checks failed ($why), but that could not be posted"
  echo "FAILED: $repo@$sha, $script: $why, log in $log"
  exit 1
fi
