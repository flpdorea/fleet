# fleet-session-cleanup - removes the folders old agent sessions left in /tmp.
#
# Claude Code gives each session a scratch folder two levels below
# /tmp/claude-<uid>, <project>/<session id> or s/<short id>, and never removes
# it. Once a day, as the context's own user, this removes the ones nobody has
# used for 3 days: whole folders or nothing, and only when
#
#   - nothing inside was changed in the last 3 days, and no file inside was
#     read. The read times of folders and symlinks don't count, since looking
#     through them, as this script does, updates them;
#   - no process of the user has it open: its working directory, open files,
#     memory maps, arguments or environment name the session;
#   - everything inside belongs to the user and is on the same file system.
#
# When any of that cannot be told, the folder stays. It logs counts only, never
# names or contents. Packaged by the Nix module with writeShellApplication.
# With --dry-run, prints the folders it would remove and removes nothing.
#
# For tests: FLEET_SESSIONS_ROOT replaces /tmp/claude-<uid>, FLEET_NOW the time.

dry_run=false
case "${1:-}" in
  "") ;;
  --dry-run) dry_run=true ;;
  *) echo "usage: fleet-session-cleanup [--dry-run]" >&2; exit 1 ;;
esac

export LC_ALL=C
me=$(id -u)
root=${FLEET_SESSIONS_ROOT:-/tmp/claude-$me}
now=${FLEET_NOW:-$(date +%s)}
uuid='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'

# Anyone can create names in /tmp: only a real folder of this user will do.
if [ -L "$root" ] || [ ! -d "$root" ] || [ ! -O "$root" ]; then
  echo "nothing to clean: no session folders of this user"
  exit 0
fi

errors=$(mktemp)
trap 'rm -f "$errors"' EXIT

# usage <folder>: prints "<state> <bytes removing it frees>", the state being
# idle, recent, foreign (not all of it is the user's) or unsure.
usage() {
  local result
  # %n and %i: a file with a link outside the folder frees nothing.
  result=$(find "$1" -xdev -printf '%y %U %D %A@ %C@ %T@ %n %i %b\n' 2>/dev/null | awk -v me="$me" -v now="$now" '
    NR == 1 { device = $3 }
    # Such as the files of a container, which the user cannot remove.
    $2 != me { foreign = 1 }
    $3 != device { unsure = 1 }
    $5 > now - 3 * 86400 || $6 > now - 3 * 86400 { recent = 1 }
    # With relatime, the kernel skips recording a read when the last recorded
    # one is less than a day old and newer than the last change.
    $1 == "f" && ($4 > now - 3 * 86400 || ($4 > now - 4 * 86400 && $4 > $5 && $4 > $6)) { recent = 1 }
    ++seen[$8] == ($1 == "d" ? 1 : $7) { blocks += $9 }
    END { print (recent ? "recent" : unsure || !NR ? "unsure" : foreign ? "foreign" : "idle"), blocks * 512 }') \
    || result="unsure 0" # find could not read all of it, whatever awk made of the rest
  echo "$result"
}

# short <session id>: sets REPLY to the name Claude Code gives the session's
# folder in s/, 12 digits from the hash of its id. A process names the session,
# not that folder.
declare -A shorts=()
short() {
  if [ -z "${shorts[$1]:-}" ]; then
    local hash
    hash=$(printf %s "$1" | sha256sum) || return 1
    printf -v hash %020u "0x${hash:0:16}"
    shorts[$1]=${hash: -12}
  fi
  REPLY=${shorts[$1]}
}

# Fills `open` with the names of the session folders in use. Fails, with the
# reason in `blocked`, when it cannot see everything the user has open.
declare -A open=()
find_open() {
  local p state cgroup parent tasks names name pids=() readable=()
  open=() blocked=""
  # Listed before this function starts any process, so $$ is all there is of
  # this job. One that ends meanwhile has nothing open any more.
  for p in /proc/[0-9]*; do
    [ -O "$p" ] && [ "$p" != "/proc/$$" ] || continue
    pids+=("$p/cmdline")
    # Following the link takes the same permission as reading the rest.
    if [ -e "$p/cwd" ]; then readable+=("$p"); continue; fi
    state=$(sed -n 's/^State:[[:space:]]*\(.\).*/\1/p' "$p/status" 2>/dev/null) || continue
    # An ended process has nothing open, unless only its main thread ended.
    tasks=("$p"/task/*)
    case "$state" in Z | X) [ ${#tasks[@]} -gt 1 ] || continue ;; esac
    # The kernel hides these from their own user for as long as they live:
    # the user's systemd manager with its (sd-pam) helper, and the keyring
    # daemon. They run no agent and work in no session folder. What the
    # manager starts has a cgroup of its own, so it is not excused here.
    cgroup=$(cat "$p/cgroup" 2>/dev/null) || continue
    case "$cgroup" in
      */user@"$me".service/init.scope | */fleet-keyring-*.service) continue ;;
    esac
    # So is the process that serves an SSH login. The user can't fake one: its
    # parent is sshd's own, run by root.
    parent=/proc/$(sed -n 's/^PPid:[[:space:]]*//p' "$p/status" 2>/dev/null) || continue
    if [ "$(cat "$p/comm" "$parent/comm" 2>/dev/null)" = $'sshd-session\nsshd-session' ] \
      && [ "$(stat -c %u "$parent" 2>/dev/null)" = 0 ]; then continue; fi
    # Any other could have any folder open.
    blocked="cannot read what process ${p#/proc/} ($(cat "$p/comm" 2>/dev/null || true)) has open"
    return 1
  done

  # Session ids and short names, wherever they appear: that covers a folder's
  # path, a relative one, and a process that only knows its session. The mounts
  # are everyone's, for containers that mount a folder. A socket's path is in
  # its network's list, not with the open files. Claude Code's own list of running sessions has the id after /clear or /resume changed it.
  names=$({
    { find "${readable[@]/%//cwd}" "${readable[@]/%//root}" "${readable[@]/%//exe}" "${readable[@]/%//fd}" \
        -maxdepth 1 -printf '%l\n' 2>"$errors" || [ $? = 1 ]; } \
      && { cat "${readable[@]/%//maps}" "${readable[@]/%//environ}" "${pids[@]}" 2>>"$errors" || [ $? = 1 ]; } \
      && { cat /proc/[0-9]*/mountinfo "${readable[@]/%//net/unix}" "$HOME"/.claude/sessions/*.json 2>/dev/null || [ $? = 1 ]; }
  } | tr '\0' '\n' | { grep -aoE "$uuid|\b[0-9]{12}\b" || [ $? = 1 ]; } | sort -u) \
    || { blocked="could not list what is open"; return 1; }
  if grep -qvE 'No such (file or directory|process)$' "$errors"; then
    blocked="could not read everything a process has open"
    return 1
  fi
  for name in $names; do
    open[$name]=1
    [ ${#name} = 12 ] || { short "$name" && open[$REPLY]=1; } || { blocked="could not hash a session id"; return 1; }
  done
}

# A process that is ending refuses to be read for a moment, just like one that
# always does: only one that still refuses after 10 tries counts.
look() {
  local try
  for try in {1..10}; do
    [ "$try" = 1 ] || sleep 0.2
    if find_open; then return 0; fi
  done
}

# Separated by NUL: a line break in a name must not make two paths of one.
mapfile -d '' folders < <(find "$root" -xdev -mindepth 2 -maxdepth 2 -type d -regextype posix-extended \
  \( -regex ".*/$uuid" -o -regex '.*/s/[0-9]{12}' \) -print0)

removed=0 freed=0 recent=0 in_use=0 foreign=0 unsure=0 failed=0 blocked="" scanned=false
for folder in "${folders[@]}"; do
  read -r state bytes < <(usage "$folder")
  if [ "$state" = idle ]; then
    # Looked up again for each folder about to go; once is enough for a dry
    # run, or when something can't be read.
    if ! $scanned || { ! $dry_run && [ -z "$blocked" ]; }; then look; scanned=true; fi
    if [ -n "$blocked" ]; then
      state=unsure
    elif [ -n "${open[${folder##*/}]:-}" ]; then
      state=open
    elif ! $dry_run; then
      read -r state bytes < <(usage "$folder")
    fi
  fi
  case "$state" in
    recent) recent=$((recent + 1)); continue ;;
    open) in_use=$((in_use + 1)); continue ;;
    foreign) foreign=$((foreign + 1)); continue ;;
    idle) ;;
    *) unsure=$((unsure + 1)); continue ;;
  esac
  if $dry_run; then
    echo "would remove $folder ($(numfmt --to=iec "$bytes"))"
  else
    # Read-only folders, such as Go's module cache, can't be emptied.
    if ! { find "$folder" -xdev -type d ! -perm -u=rwx -exec chmod u+rwx {} + \
      && rm -rf --one-file-system -- "$folder"; } 2>/dev/null; then
      failed=$((failed + 1))
      continue
    fi
  fi
  removed=$((removed + 1)) freed=$((freed + bytes))
done

$dry_run && verb="would remove" || verb=removed
[ -z "$blocked" ] || echo "kept the unused folders: $blocked"
echo "$(date +%FT%T%z) $verb $removed session folders, $(numfmt --to=iec "$freed"); kept $recent used in the last 3 days, $in_use open, $foreign with files of other users, $unsure that could not be checked"
if [ "$failed" -gt 0 ]; then
  echo "failed to remove $failed session folders" >&2
  exit 1
fi
