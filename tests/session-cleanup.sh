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

# A process under another user id, in a container that mounts all the session
# folders, keeps the one it works in. Runs as root of a user namespace, which
# can make both users: 1000 cleans up, and its container's process is 2000.
if [ "${1:-}" = container ]; then
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  held=$(cat /proc/sys/kernel/random/uuid) idle=$(cat /proc/sys/kernel/random/uuid)
  mkdir -p "$work/root/-a-project/$held" "$work/root/-a-project/$idle" "$work/home" "$work/mnt"
  cp "$script" "$work/script" # the other user may not reach this checkout
  chmod 755 "$work"
  chown -R 1000:1000 "$work"
  python3 - "$work" "$held" <<'PY'
import ctypes, os, sys, time
work, held = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
ready, mapped, done = os.pipe(), os.pipe(), os.pipe()
pid = os.fork()
if pid == 0:
    os.setgroups([]); os.setresgid(1000, 1000, 1000); os.setresuid(1000, 1000, 1000)
    libc.prctl(4, 1, 0, 0, 0)  # changing user hid it from its user
    assert libc.unshare(0x10000000 | 0x20000) == 0  # user and mount namespaces
    os.write(ready[1], b"x"); os.read(mapped[0], 1)
    assert libc.mount(f"{work}/root".encode(), f"{work}/mnt".encode(), None, 4096, None) == 0
    os.setresuid(1, 1, 1)
    libc.prctl(4, 1, 0, 0, 0)
    os.chdir(f"{work}/mnt/-a-project/{held}")
    os.write(done[1], b"x"); os.closerange(0, 100); time.sleep(300)
os.read(ready[0], 1)
open(f"/proc/{pid}/uid_map", "w").write("0 1000 1\n1 2000 1\n")
os.write(mapped[1], b"x"); os.close(done[1])
assert os.read(done[0], 1) == b"x"
PY
  setpriv --reuid 1000 --regid 1000 --clear-groups env HOME="$work/home" FLEET_SESSIONS_ROOT="$work/root" \
    FLEET_NOW=$(($(date +%s) + 10 * 86400)) bash -euo pipefail "$work/script" >"$work/out" 2>&1 || true
  if [ -d "$work/root/-a-project/$held" ] && [ ! -e "$work/root/-a-project/$idle" ] && grep -q ' 1 open' "$work/out"; then
    exit 0
  fi
  echo "failed: a container's process"
  cat "$work/out"
  exit 1
fi
container=(unshare -r --map-auto -p -f --mount-proc --kill-child)
if [ -z "${FLEET_TEST_ISOLATED:-}" ]; then
  if "${container[@]}" true 2>/dev/null; then
    "${container[@]}" "$BASH" "$0" container || export FLEET_TEST_FAILED=1
  else
    echo "skipped: this system can't make a container with other user ids"
  fi
fi

# Where the system allows it, run among this test's processes only: one of the
# user's that can't be read would change the results.
if [ -z "${FLEET_TEST_ISOLATED:-}" ] && unshare -U --map-current-user -p -f --mount-proc true 2>/dev/null; then
  FLEET_TEST_ISOLATED=1 exec unshare -U --map-current-user -p -f --mount-proc "$BASH" "$0"
fi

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

failed=${FLEET_TEST_FAILED:-0} count=0
check() { count=$((count + 1)); "$@" || { echo "case $count failed: $*"; failed=1; }; }
gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
run() {
  HOME=$work/home FLEET_SESSIONS_ROOT=$root FLEET_NOW=$((now + ${ahead:-10} * day)) \
    PATH=$work/bin:$PATH bash -euo pipefail "$script" "$@" >"$work/out" 2>&1 || { echo "exit $?"; cat "$work/out"; failed=1; }
}
# run_failing: a run expected to fail, with its exit status in $status
run_failing() {
  status=0
  { HOME=$work/home FLEET_SESSIONS_ROOT=$root FLEET_NOW=$((now + 10 * day)) PATH=$work/bin:$PATH \
    bash -euo pipefail "$script" >"$work/out" 2>&1 || status=$?; } 2>/dev/null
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
leftover=$root/removing.abc/$(short "$(uuid)") # of a run that was killed
mkdir -p "$leftover/scratchpad"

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
# A socket bound by a relative name, whose process then left the folder.
in_relative=$(session)
hold python3 -c 'import os, socket, sys, time
os.chdir(sys.stdin.readline().strip()); s = socket.socket(socket.AF_UNIX); s.bind("a b.sock"); s.listen(); os.chdir("/"); time.sleep(300)' <<<"$in_relative/scratchpad"
unbound=$(session) # a socket file nothing listens on any more
python3 -c 'import os, socket, sys; os.chdir(sys.argv[1]); socket.socket(socket.AF_UNIX).bind("old.sock")' "$unbound"
# A thread with a working directory, or open files, of its own.
in_thread_cwd=$(session)
in_thread_fd=$(session)
for flag in 0x200 0x400; do
  hold python3 -c 'import ctypes, os, sys, threading, time
flag = int(sys.argv[1], 16); path = sys.stdin.readline().strip()
def work():
    assert ctypes.CDLL(None).unshare(flag) == 0
    os.chdir(path) if flag == 0x200 else os.open(path + "/deep/file", os.O_RDONLY)
    time.sleep(300)
threading.Thread(target=work).start()' "$flag" <<<"$([ "$flag" = 0x200 ] && echo "$in_thread_cwd" || echo "$in_thread_fd")/scratchpad"
done
opens=11
mounted=$(session)
mkdir "$work/mnt"
if unshare -rm mount --bind "$mounted" "$work/mnt" 2>/dev/null; then
  opens=12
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

goes=("$old" "$linked" "$unwritable" "$listed" "$read_long_ago" "$oldshort" "$broken" "$unbound" "$leftover")
stays=("$changed/scratchpad/old" "$changed/scratchpad/deep/file" "$was_read/scratchpad/deep/file"
  "$read_relatime/scratchpad/deep/file" "$in_cwd/scratchpad/deep/file" "$in_fd/scratchpad/deep/file"
  "$in_map/scratchpad/deep/file" "$in_args/scratchpad/deep/file" "$in_env/scratchpad/deep/file"
  "$by_id/scratchpad" "$by_file/scratchpad" "$closed/scratchpad/deep" "$twin" "$in_socket/s"
  "$in_relative/scratchpad/deep/file" "$in_thread_cwd/scratchpad/deep/file" "$in_thread_fd/scratchpad/deep/file" "$root/bundled-skills/2.1.0" "$root/tmp.abc" "$real" "$work/outside/file")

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
check says "removed 9 session folders"
check says "3 used in the last 3 days, $opens open, 0 with files of other users, 1 that could not be checked"
check test "$(wc -l <"$work/out")" = 1 # no names, no errors

[ -z "$mounted" ] || check test -e "$mounted/scratchpad/deep/file"

# Each folder is checked again right before it goes: removing the first of two
# opens the other, and looking for open folders changes one.
root=$work/again
first=$(session)
second=$(session)
cat >"$work/bin/rm" <<RM
#!/usr/bin/env bash
case "\$*" in *"${first##*/}") other=$second ;; *"${second##*/}") other=$first ;; *) exec "$(command -v rm)" "\$@" ;; esac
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

# before <command>: makes the job's next run do this function's input, once,
# right before it first runs the command.
before() {
  rm -f "$work/bin"/*
  rm -f "$work/ran"
  { echo "#!$BASH"; echo "PATH=\${PATH#*:}; if [ ! -e '$work/ran' ]; then : >'$work/ran'"; cat; echo "fi; exec $1 \"\$@\""; } >"$work/bin/$1"
  chmod +x "$work/bin/$1"
}
in_bin() { compgen -G "$root/removing.*" >/dev/null; }

# A project's folder moved away during the run, with a link left in its place:
# before the last look, right before the job moves the session, and after that.
for step in sort mv; do
  root=$work/swap-$step
  swapped=$(session)
  moved=$work/moved-$step
  before "$step" <<<"mv '$root/-a-project' '$moved'; ln -s '$moved' '$root/-a-project'"
  run
  check test -L "$root/-a-project"
  check test -e "$moved/${swapped##*/}/scratchpad/deep/file"
  check says "removed 0 session folders"
  check says "1 that could not be checked"
  check eval '! in_bin'
done
root=$work/swap-rm
swapped=$(session)
mkdir -p "$work/other/${swapped##*/}"
before rm <<<"mv '$root/-a-project' '$work/moved-rm'; ln -s '$work/other' '$root/-a-project'"
run
check test -e "$work/other/${swapped##*/}"
check says "removed 1 session folders"

# The same with the folder of all the projects, and with the session's own.
root=$work/swap-root
swapped=$(session)
before sort <<<"mv '$root' '$work/moved-root'; ln -s '$work/moved-root' '$root'"
run
check test -e "$work/moved-root/-a-project/${swapped##*/}/scratchpad/deep/file"
check says "removed 0 session folders"
root=$work/swap-root-late # once the session was moved aside
swapped=$(session)
before mv <<<"mv \"\$@\"; mv '$root' '$work/moved-late'; ln -s '$work/moved-late' '$root'; exit 0"
run
check test -e "$work/moved-late/-a-project/${swapped##*/}/scratchpad/deep/file"
check says "removed 0 session folders"
root=$work/emptied # all that is in it moved out, with the session set aside
moved=$work/moved-all
swapped=$(session)
mkdir "$moved"
before mv <<<"mv \"\$@\"; mv '$root'/* '$moved'; exit 0"
run
check test -e "$moved/-a-project/${swapped##*/}/scratchpad/deep/file"
check says "removed 0 session folders"
check says "1 that could not be checked"
root=$work/swap-session
swapped=$(session)
before sort <<<"mv '$swapped' '$work/moved-session'; ln -s '$work/moved-session' '$swapped'"
run
check test -L "$swapped"
check test -e "$work/moved-session/scratchpad/deep/file"
check says "removed 0 session folders"

# A process that starts using the folder after the check that it is not open:
# it goes back, whole.
root=$work/late-open
late=$(session)
before mv <<<"env -C '$late/scratchpad' sleep 300 >/dev/null 2>&1 & echo \$! >'$work/late'; sleep 0.3"
run
pids+=("$(cat "$work/late")")
check test -e "$late/scratchpad/deep/file"
check says "removed 0 session folders"
check says "1 open"
check eval '! in_bin'

# Its path is taken by then: both stay, and the job says where.
root=$work/taken
late=$(session)
before mv <<<"SCRATCH=${late##*/} sleep 300 >/dev/null 2>&1 & echo \$! >'$work/late'; mv \"\$@\"; mkdir -p '$late/new'; exit 0"
run_failing
pids+=("$(cat "$work/late")")
check test "$status" = 1
check says "could not put back 1 session folders"
check test -e "$late/new"
check test -e "$(echo "$root"/removing.*)/${late##*/}/scratchpad/deep/file"

# Stopped once it had moved the folder: it goes back.
root=$work/stopped
late=$(session)
before mv <<<"mv \"\$@\"; kill \$PPID; exit 0"
run_failing
check test "$status" -gt 128
check test -e "$late/scratchpad/deep/file"
check eval '! in_bin'

# Another folder mounted in place of a project's.
if [ -n "$mounted" ]; then
  root=$work/covered
  mkdir -p "$root/-a-project" "$work/cover"
  covered=$work/cover/$(uuid)
  mkdir "$covered"
  # shellcheck disable=SC2016 # the inner shell expands it
  HOME=$work/home FLEET_SESSIONS_ROOT=$root FLEET_NOW=$((now + 10 * day)) unshare -rmpf --mount-proc \
    bash -euc 'mount --bind "$1" "$2"; exec bash -euo pipefail "$3"' - "$work/cover" "$root/-a-project" "$script" >"$work/out" 2>&1 || true
  check test -e "$covered"
  check says "1 that could not be checked"
fi

rm -f "$work/bin"/*

# An unpacked archive keeps its old times: when it was unpacked counts.
root=$work/unpacked
unpacked=$(session)
find "$unpacked" -depth -exec touch -d "@$((now - 30 * day))" {} +
ahead=0
run
check says "1 used in the last 3 days"
ahead=10

# With the clock where moving the folder aside counts as a recent change, that
# move alone does not keep it.
root=$work/just-idle
idle=$(session)
touch -a -d "@$((now - 30 * day))" "$idle/scratchpad/deep/file"
made=$(date +%s)
sleep 3
HOME=$work/home FLEET_SESSIONS_ROOT=$root FLEET_NOW=$((made + 3 * day + 2)) bash -euo pipefail "$script" >"$work/out" 2>&1 || failed=1
check gone "$idle"

# A project named -, which cd takes for the previous folder.
root=$work/dash
dash=$root/-/$(uuid)
mkdir -p "$dash"
run
check gone "$dash"
check says "removed 1 session folders"
check test "$(wc -l <"$work/out")" = 1 # no path in the log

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
