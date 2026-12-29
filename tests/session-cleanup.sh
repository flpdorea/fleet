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

# Where the system allows it, run among this test's processes only: one of the
# user's that can't be read would change the results.
if [ -z "${FLEET_TEST_ISOLATED:-}" ] && unshare -U --map-current-user -p -f --mount-proc true 2>/dev/null; then
  FLEET_TEST_ISOLATED=1 exec unshare -U --map-current-user -p -f --mount-proc "$BASH" "$0"
fi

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
mkdir -p "$root" "$work/bin" "$work/home/.claude/sessions"
now=$(date +%s)
day=86400

failed=0 count=0
check() { count=$((count + 1)); "$@" || { echo "case $count failed: $*"; failed=1; }; }
gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
run() {
  HOME=$work/home FLEET_SESSIONS_ROOT=$root FLEET_NOW=$((now + ${ahead:-10} * day)) \
    PATH=$work/bin:$PATH bash -euo pipefail "$script" "$@" >"$work/out" 2>&1 || { echo "exit $?"; cat "$work/out"; failed=1; }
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
hold python3 -c 'import mmap, os, sys, time
f = open(sys.stdin.readline().strip()); m = mmap.mmap(f.fileno(), 0, prot=mmap.PROT_READ); f.close(); os.closerange(3, 100); time.sleep(300)' <<<"$in_map/scratchpad/deep/file"
in_socket=$(session)
hold python3 -c 'import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.bind(sys.stdin.readline().strip()); s.listen(); time.sleep(300)' <<<"$in_socket/s"
opens=8
mounted=$(session)
mkdir "$work/mnt"
if unshare -rm mount --bind "$mounted" "$work/mnt" 2>/dev/null; then
  opens=9
  # shellcheck disable=SC2016 # the inner shell expands it
  hold unshare -rm bash -c 'read -r from; mount --bind "$from" "$1"; exec sleep 300' - "$work/mnt" <<<"$mounted"
else
  echo "skipped: this system can't mount as a user"
  rm -r "$mounted"
  mounted=""
fi
hold python3 -c 'import os, time; os.fork() or os._exit(0); time.sleep(300)' # with an ended child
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

# A line break in a project's name: not the folder its first line names.
twin=$root/line/$(uuid)
broken=$root/line$'\n'break/$(uuid)
mkdir -p "$twin" "$broken"
hold env "SCRATCH=$twin" sleep 300
opens=$((opens + 1))

# Not session folders: these stay.
mkdir -p "$root/bundled-skills/2.1.0" "$root/tmp.abc" "$work/elsewhere"
real=$work/elsewhere/$(uuid)
mkdir "$real"
ln -s "$work/elsewhere" "$root/-linked-project"
ln -s "$work/outside" "$root/-a-project/$(uuid)"
sleep 1 # the processes above have opened their files

goes=("$old" "$linked" "$unwritable" "$listed" "$read_long_ago" "$oldshort" "$broken")
stays=("$changed/scratchpad/old" "$changed/scratchpad/deep/file" "$was_read/scratchpad/deep/file"
  "$read_relatime/scratchpad/deep/file" "$in_cwd/scratchpad/deep/file" "$in_fd/scratchpad/deep/file"
  "$in_map/scratchpad/deep/file" "$in_args/scratchpad/deep/file" "$in_env/scratchpad/deep/file"
  "$by_id/scratchpad" "$by_file/scratchpad" "$closed/scratchpad/deep" "$twin" "$in_socket/s" "$root/bundled-skills/2.1.0" "$root/tmp.abc" "$real" "$work/outside/file")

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

# So could one whose main thread ended while another runs.
hold python3 -c 'import ctypes, threading, time
threading.Thread(target=time.sleep, args=(300,)).start(); ctypes.CDLL(None).pthread_exit(None)'
headless=${pids[-1]}
sleep 1
run
check says "kept the unused folders: cannot read what process $headless "
for dir in "${goes[@]}"; do check test -e "$dir"; done
kill "$headless"
wait "$headless" 2>/dev/null || true

# One that is only ending does not stop the job.
hold python3 -c 'import ctypes, time; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); time.sleep(1.2)'
sleep 0.5

run
for dir in "${goes[@]}"; do check gone "$dir"; done
for path in "${stays[@]}"; do check test -e "$path"; done
check says "removed 7 session folders"
check says "3 used in the last 3 days, $opens open, 0 with files of other users, 1 that could not be checked"
check test "$(grep -c "$root" "$work/out")" = 0

[ -z "$mounted" ] || check test -e "$mounted/scratchpad/deep/file"

# Each folder is checked again right before it goes: removing the first of two
# opens the other, and looking for open folders changes one.
root=$work/again
first=$(session)
second=$(session)
cat >"$work/bin/rm" <<RM
#!/usr/bin/env bash
case "\$*" in *"$first") other=$second ;; *"$second") other=$first ;; *) exec "$(command -v rm)" "\$@" ;; esac
SCRATCH=\$other sleep 300 >/dev/null 2>&1 &
echo \$! >"$work/late"
exec "$(command -v rm)" "\$@"
RM
chmod +x "$work/bin/rm"
run
pids+=("$(cat "$work/late")")
"$(type -P rm)" "$work/bin/rm"
check says "removed 1 session folders"
check says "1 open"
root=$work/late-change
late=$(session)
cat >"$work/bin/sort" <<SORT
#!/usr/bin/env bash
touch -d "@$((now + 9 * day))" "$late/scratchpad"
exec "$(command -v sort)" "\$@"
SORT
chmod +x "$work/bin/sort"
run
rm "$work/bin/sort"
check says "removed 0 session folders"
check test -e "$late/scratchpad/deep/file"

# An unpacked archive keeps its old times: when it was unpacked counts.
root=$work/unpacked
unpacked=$(session)
find "$unpacked" -depth -exec touch -d "@$((now - 30 * day))" {} +
ahead=0
run
check says "1 used in the last 3 days"
ahead=10

# Nothing to do, and no folder at all.
root=$work/sessions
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
