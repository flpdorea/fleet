#!/usr/bin/env bash
# Runs nix/session-cleanup.sh on temporary folders it creates, with real
# processes holding some of them open. Needs Linux and python3.
#
#   tests/session-cleanup.sh
#
# Nothing can set a file's change time back, so the script is told that now is
# 10 days ahead: whatever the test creates is 10 days old, and what must look
# recent gets a time close to that.
set -euo pipefail
script=$(cd "$(dirname "$0")/.." && pwd)/nix/session-cleanup.sh
work=$(mktemp -d)
pids=()
cleanup() {
  [ ${#pids[@]} -eq 0 ] || kill "${pids[@]}" 2>/dev/null || true
  chmod -R u+rwx "$work"
  rm -rf "$work"
}
trap cleanup EXIT
root=$work/sessions
mkdir -p "$root" "$work/home/.claude/sessions"
now=$(date +%s)
day=86400

failed=0 count=0
check() { count=$((count + 1)); "$@" || { echo "case $count failed: $*"; failed=1; }; }
gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
run() {
  HOME=$work/home FLEET_SESSIONS_ROOT=$root FLEET_NOW=$((now + 10 * day)) \
    bash -euo pipefail "$script" "$@" >"$work/out" 2>&1 || { echo "exit $?"; cat "$work/out"; failed=1; }
}
says() { grep -qF -- "$1" "$work/out" || { cat "$work/out"; return 1; }; }
# at <days ago> <touch option> <file>: sets its read (-a) or change (-m) time
at() { touch -h "$2" -d "@$((now + (10 - $1) * day))" "$3"; }
uuid() { cat /proc/sys/kernel/random/uuid; }
session() { # prints a new session folder, with an old file
  local dir
  dir=$root/-a-project/$(uuid)
  mkdir -p "$dir/scratchpad/deep"
  echo data >"$dir/scratchpad/deep/file"
  echo "$dir"
}
# Runs a command in the background, with this function's own input.
hold() { { "$@" <&3 >/dev/null 2>&1 & } 3<&0; pids+=($!); }
short() { python3 -c 'import hashlib, sys; print("%012d" % (int(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:16], 16) % 10**12))' "$1"; }

# Unused: these go.
old=$(session)
linked=$(session)
mkdir "$work/outside"
echo keep >"$work/outside/file"
ln -s "$work/outside" "$linked/scratchpad/link"
at 0 -a "$linked/scratchpad/link" # a symlink's own times: reading does not count,
at 9 -m "$linked/scratchpad/link" # changing does
unwritable=$(session) # such as Go's module cache
chmod 555 "$unwritable/scratchpad/deep"
listed=$(session) # reading a directory is not using it
at 0 -a "$listed/scratchpad"
at 9 -m "$listed/scratchpad"
read_long_ago=$(session)
at 5 -a "$read_long_ago/scratchpad/deep/file"
oldshort=$root/s/$(short "$(uuid)")
mkdir -p "$oldshort/scratchpad"

# Used within 3 days: these stay whole.
changed=$(session)
at 2 -m "$changed/scratchpad/deep/file"
echo old >"$changed/scratchpad/old"
was_read=$(session)
at 2 -a "$was_read/scratchpad/deep/file"
read_relatime=$(session) # the kernel may not have recorded a read of the day after
touch -a -d "@$((now + 10 * day - 7 * day / 2))" "$read_relatime/scratchpad/deep/file"

# Open: these stay.
in_cwd=$(session)
hold env -C "$in_cwd/scratchpad" sleep 300
in_fd=$(session)
hold python3 -c 'import sys, time; f = open(sys.stdin.readline().strip()); time.sleep(300)' <<<"$in_fd/scratchpad/deep/file"
in_map=$(session)
hold python3 -c 'import mmap, sys, time
f = open(sys.stdin.readline().strip()); m = mmap.mmap(f.fileno(), 0, prot=mmap.PROT_READ); f.close(); time.sleep(300)' <<<"$in_map/scratchpad/deep/file"
in_args=$(session)
hold python3 -c 'import time; time.sleep(300)' "$in_args/scratchpad"
in_env=$(session)
hold env "SCRATCH=$in_env" sleep 300
id=$(uuid)
by_id=$root/s/$(short "$id")
mkdir -p "$by_id/scratchpad"
hold env "SESSION=$id" sleep 300
id=$(uuid)
by_file=$root/s/$(short "$id")
mkdir -p "$by_file/scratchpad"
echo "{\"sessionId\":\"$id\"}" >"$work/home/.claude/sessions/1.json"

# What is inside cannot be told: this stays.
closed=$(session)
chmod 000 "$closed/scratchpad/deep"

# Not session folders: these stay.
mkdir -p "$root/bundled-skills/2.1.0" "$root/tmp.abc" "$work/elsewhere"
real=$work/elsewhere/$(uuid)
mkdir "$real"
ln -s "$work/elsewhere" "$root/-linked-project"
ln -s "$work/outside" "$root/-a-project/$(uuid)"
sleep 1 # the processes above have opened their files

goes=("$old" "$linked" "$unwritable" "$listed" "$read_long_ago" "$oldshort")
stays=("$changed/scratchpad/old" "$changed/scratchpad/deep/file" "$was_read/scratchpad/deep/file"
  "$read_relatime/scratchpad/deep/file" "$in_cwd/scratchpad/deep/file" "$in_fd/scratchpad/deep/file"
  "$in_map/scratchpad/deep/file" "$in_args/scratchpad/deep/file" "$in_env/scratchpad/deep/file"
  "$by_id/scratchpad" "$by_file/scratchpad" "$closed/scratchpad/deep" "$root/bundled-skills/2.1.0" "$root/tmp.abc" "$real" "$work/outside/file")

before=$({ find "$root" 2>/dev/null || true; } | sort)
run --dry-run
check test "$({ find "$root" 2>/dev/null || true; } | sort)" = "$before"
for dir in "${goes[@]}"; do check says "would remove $dir"; done
check test "$(grep -c "^would remove /" "$work/out")" = ${#goes[@]}

# A process whose files cannot be read could be using any of them.
hold python3 -c 'import ctypes, time; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); time.sleep(300)'
unreadable=${pids[-1]}
sleep 1
run
check says "python3"
for dir in "${goes[@]}"; do check test -e "$dir"; done
kill "$unreadable"
wait "$unreadable" 2>/dev/null || true

run
for dir in "${goes[@]}"; do check gone "$dir"; done
for path in "${stays[@]}"; do check test -e "$path"; done
check says "removed 6 session folders"
check says "3 used in the last 3 days, 7 open, 0 with files of other users, 1 that could not be checked"
check test "$(grep -c "$root" "$work/out")" = 0

# Nothing to do, and no folder at all.
run
check says "removed 0 session folders"
root=$work/none
run
check says "nothing to clean"

# Someone else could have made the folder's name a link to anything.
trap_target=$(session)
ln -s "$work/none" "$work/link"
root=$work/link
run
check says "nothing to clean"
check test -e "$trap_target"

[ "$failed" = 0 ] || exit 1
echo "session-cleanup: $count cases passed"
