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
#     memory maps, arguments or environment name the session, or a socket it
#     bound may be one inside;
#   - everything inside belongs to the user and is on the same file system.
#
# When any of that cannot be told, the folder stays. A folder that passes is
# moved aside, checked again there, and only then removed or put back: from then
# on nothing can start using it by its path, and a link put in place of its
# project cannot send the removal elsewhere.
#
# It logs counts only, never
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

# From here on this works from inside the folder, which stays the same one
# whatever its path comes to name: in_place tells whether it still names it.
in_place() { [ "$(stat -c %d:%i . "$root" 2>/dev/null)" = "$root_id"$'\n'"$root_id" ]; }
cd -P -- "$root" || exit 1
root_id=$(stat -c %d:%i .)
in_place && [ -O . ] || { echo "nothing to clean: the folder was just replaced"; exit 0; }
exec {root_fd}<.

errors=$(mktemp)
bin="" bin_fd="" claimed=""
finish() {
  # Stopped halfway: the folder, or what is left of it, goes back.
  [ -z "$claimed" ] || put_back || true
  rm -f "$errors"
  [ -z "$bin" ] || rmdir "/proc/self/fd/$root_fd/$bin" 2>/dev/null || true
}
trap finish EXIT

# claim <project>/<session>: moves the folder into $bin, a folder of this run's
# own next to the projects, and goes there. Fails, moving nothing, when the
# project is not the real folder at that path any more. The session keeps its
# name, so what has it open still shows.
claim() {
  local project=${1%/*} session=${1##*/} ids
  if [ -z "$bin" ]; then
    bin=$(mktemp -d removing.XXXXXXXXXX) || return 1
    exec {bin_fd}<"$bin" || return 1
  fi
  # Without the ./, a project named - would be the previous folder.
  cd -P -- "./$project" 2>/dev/null || return 1
  # stat does not follow a link, and .. is where this folder really is.
  mapfile -t ids < <(stat -c %d:%i .. "$root" . "../$project" 2>/dev/null)
  [ "${#ids[@]}" = 4 ] && [ "${ids[0]}" = "$root_id" ] && [ "${ids[1]}" = "$root_id" ] \
    && [ "${ids[2]}" = "${ids[3]}" ] && [ -d "$session" ] && [ ! -L "$session" ] || return 1
  # Moving a folder takes write permission on it.
  [ -w "$session" ] || chmod -h u+rwx "$session" 2>/dev/null || return 1
  # Both names start from the project this is in. Were it moved away just now,
  # ../$bin would not exist there. A mounted folder can't be moved out either.
  claimed=$1
  mv --no-copy -T -- "$session" "../$bin/$session" 2>/dev/null || { claimed=""; return 1; }
  cd -P "/proc/self/fd/$bin_fd" || return 1
}

# Undoes claim. When the path is taken by now, the folder stays in $bin.
put_back() {
  local from=$claimed
  claimed=""
  cd -P "/proc/self/fd/$bin_fd" && mv --no-copy -T -- "${from##*/}" "../$from" 2>/dev/null
}

# usage <folder> [moved]: prints "<state> <bytes removing it frees>", the state
# being idle, recent, foreign (not all of it is the user's) or unsure. Moving a
# folder aside changed its own change time, which then does not count.
usage() {
  local result
  # %n and %i: a file with a link outside the folder frees nothing.
  result=$(find "$1" -xdev -printf '%y %U %D %A@ %C@ %T@ %n %i %b\n' 2>/dev/null | awk -v me="$me" -v now="$now" -v moved="${2:-}" '
    NR == 1 { device = $3 }
    # Such as the files of a container, which the user cannot remove.
    $2 != me { foreign = 1 }
    $3 != device { unsure = 1 }
    ($5 > now - 3 * 86400 && !(moved && NR == 1)) || $6 > now - 3 * 86400 { recent = 1 }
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
last_word='s/.*[/ ]//' # a name can have spaces or line breaks
find_open() {
  local p state cgroup parent tasks sockets names name pids=() readable=() visible=()
  open=() blocked="" sockets=""
  # Listed before this function starts any process, so $$ is all there is of
  # this job. One that ends meanwhile has nothing open any more.
  for p in /proc/[0-9]*; do
    [ "$p" != "/proc/$$" ] || continue
    if [ ! -O "$p" ]; then
      # One in a container of the user's, under another user id: its open files
      # and environment stay hidden, but not the rest. Not so for other users'.
      [ ! -e "$p/cwd" ] || visible+=("$p")
      continue
    fi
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

  # The bound sockets, and the last word of each one's path for bound_in.
  sockets=$({ cat /dev/null "${readable[@]/%//net/unix}" "${visible[@]/%//net/unix}" 2>/dev/null || [ $? = 1 ]; } | awk '!seen[$0]++') \
    || { blocked="could not list the sockets"; return 1; }
  bound=$(sed "$last_word" <<<"$sockets") || { blocked="could not list the sockets"; return 1; }

  # Session ids and short names, wherever they appear: that covers a folder's
  # path, a relative one, and a process that only knows its session. Threads can
  # have a working directory and open files of their own. The mounts are
  # everyone's, for containers that mount a folder. A socket's path is in its
  # network's list, not with the open files. Claude Code's own list of running
  # sessions has the id after /clear or /resume changed it.
  names=$({
    { for p in "${readable[@]}"; do printf '%s\0' "$p/exe" "$p"/task/*/{cwd,root,fd}; done
      for p in "${visible[@]}"; do printf '%s\0' "$p/exe" "$p"/task/*/{cwd,root}; done
    } | { # shellcheck disable=SC2185 # the paths come from stdin
        find -files0-from - -maxdepth 1 -printf '%l\n' 2>"$errors" || [ $? = 1 ]; } \
      && { cat /dev/null "${readable[@]/%//maps}" "${visible[@]/%//maps}" "${readable[@]/%//environ}" "${pids[@]}" 2>>"$errors" || [ $? = 1 ]; } \
      && { cat /proc/[0-9]*/mountinfo "${visible[@]/%//cmdline}" "$HOME"/.claude/sessions/*.json 2>/dev/null || [ $? = 1 ]; } \
      && printf '%s\n' "$sockets"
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

# bound_in <folder>: whether a bound socket has the name of a socket file inside.
# One bound by a relative name shows only that, wherever its process went since.
bound_in() {
  grep -qxFf <(find "$1" -xdev -type s -printf '%f\n' 2>/dev/null | sed "$last_word") <<<"$bound"
}

# busy <folder>: sets state when, by the last look, it is open or can't be told.
busy() {
  if [ -n "$blocked" ]; then
    state=unsure
  elif [ -n "${open[${1##*/}]:-}" ] || bound_in "$1"; then
    state=open
  else
    return 1
  fi
}

# Separated by NUL: a line break in a name must not make two paths of one. A run
# that was killed can have left a folder in its $bin.
mapfile -d '' folders < <(find . -xdev -mindepth 2 -maxdepth 2 -type d -regextype posix-extended \
  \( -regex ".*/$uuid" -o -regex '\./(s|removing\.[^/]+)/[0-9]{12}' \) -print0)

removed=0 freed=0 recent=0 in_use=0 foreign=0 unsure=0 failed=0 stranded=0 blocked="" bound="" scanned=false
for folder in "${folders[@]}"; do
  folder=${folder#./}
  read -r state bytes < <(usage "./$folder")
  if [ "$state" = idle ]; then
    # Looked up again for each folder about to go; once is enough for a dry
    # run, or when something can't be read.
    if ! $scanned || { ! $dry_run && [ -z "$blocked" ]; }; then look; scanned=true; fi
    if ! busy "./$folder" && ! $dry_run; then
      if claim "$folder"; then
        # Whatever got in before the move shows now, and nothing can after it.
        session=./${folder##*/}
        look
        busy "$session" || read -r state bytes < <(usage "$session" moved)
        # The whole of the user's folder may have been moved away as well, or
        # all that is in it, $bin included.
        if [ "$state" = idle ] && ! { [ "$(stat -c %d:%i ..)" = "$root_id" ] \
          && (cd -P "/proc/self/fd/$root_fd" && in_place); }; then state=unsure; fi
        if [ "$state" = idle ]; then
          # Read-only folders, such as Go's module cache, can't be emptied.
          if { find "$session" -xdev -type d ! -perm -u=rwx -exec chmod u+rwx {} + \
            && rm -rf --one-file-system -- "$session"; } 2>/dev/null; then
            claimed=""
          else
            state=failed
          fi
        fi
        [ -z "$claimed" ] || put_back || stranded=$((stranded + 1))
      else
        state=unsure
      fi
      cd -P "/proc/self/fd/$root_fd" || exit 1
    fi
  fi
  case "$state" in
    recent) recent=$((recent + 1)); continue ;;
    open) in_use=$((in_use + 1)); continue ;;
    foreign) foreign=$((foreign + 1)); continue ;;
    failed) failed=$((failed + 1)); continue ;;
    idle) ;;
    *) unsure=$((unsure + 1)); continue ;;
  esac
  ! $dry_run || echo "would remove $root/$folder ($(numfmt --to=iec "$bytes"))"
  removed=$((removed + 1)) freed=$((freed + bytes))
done

$dry_run && verb="would remove" || verb=removed
[ -z "$blocked" ] || echo "kept the unused folders: $blocked"
echo "$(date +%FT%T%z) $verb $removed session folders, $(numfmt --to=iec "$freed"); kept $recent used in the last 3 days, $in_use open, $foreign with files of other users, $unsure that could not be checked"
[ "$failed" = 0 ] || echo "failed to remove $failed session folders" >&2
[ "$stranded" = 0 ] || echo "could not put back $stranded session folders: they are in $root/$bin" >&2
[ "$((failed + stranded))" = 0 ] || exit 1
