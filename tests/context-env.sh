#!/usr/bin/env bash
# Checks that a context's env (homes/contexts.nix) reaches that context only:
# its login shells, which is also where Orca takes the environment of its
# terminals and agents from, and its Orca server; and the same for the vitest
# queue (vitestSlots). It evaluates the CI machine and builds nothing. The
# expected value is the one in homes/contexts.nix.
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0

check() { # <what> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: expected '$2', got '$3'" >&2
    fail=1
  fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nix eval --json .#nixosConfigurations.ci.config --apply 'c: {
  # What /etc/profile sources on NixOS.
  login = c.system.build.setEnvironment.text;
  server = builtins.mapAttrs (ctx: _: c.systemd.services."orca-serve-${ctx}".environment)
    { personal = null; work = null; };
  install = c.system.activationScripts.fleetVitestQueue;
  contexts = builtins.fromJSON c.environment.etc."fleet/contexts.json".text;
}' >"$tmp/env.json"
jq -r .login "$tmp/env.json" >"$tmp/set-environment"

# The vitest queue is loaded only where its file is, which is not on the machine
# that runs this test: a copy of the login shell's setup looks elsewhere for it.
queue=/var/lib/fleet/vitest-queue/preload.js
touch "$tmp/preload.js"
sed "s#$queue#$tmp/preload.js#g" "$tmp/set-environment" >"$tmp/set-environment-queue"

node_options() { # <user> <file to source> [NODE_OPTIONS before]
  env -i USER="$1" HOME="/home/$1" PATH="$PATH" ${3:+"NODE_OPTIONS=$3"} bash --norc -c \
    '. "$1"; echo "${NODE_OPTIONS-unset}"' _ "$2"
}

login() { # <user>: VITEST_MAX_WORKERS in that user's login shell
  env -i USER="$1" HOME="/home/$1" PATH="$PATH" bash --norc -c \
    '. "$1"; echo "${VITEST_MAX_WORKERS-unset}"' _ "$tmp/set-environment"
}

server() { # <context>: VITEST_MAX_WORKERS in its Orca server's unit
  jq -r --arg c "$1" '.server[$c].VITEST_MAX_WORKERS // "unset"' "$tmp/env.json"
}

want=$(jq -r '.contexts.work.env.VITEST_MAX_WORKERS // "unset"' "$tmp/env.json")
check "work login shell ($want)" "$want" "$(login work)"
check "work Orca server ($want)" "$want" "$(server work)"
check "personal login shell" unset "$(login personal)"
check "personal Orca server" unset "$(server personal)"
check "root login shell" unset "$(login root)"

load="--require $tmp/preload.js"
check "work has 2 vitest slots" 2 "$(jq -r '.contexts.work.vitestSlots' "$tmp/env.json")"
check "personal has no vitest slots" null "$(jq -r '.contexts.personal.vitestSlots' "$tmp/env.json")"
check "work login shell loads the queue" "$load" "$(node_options work "$tmp/set-environment-queue")"
check "work login shell keeps other options" "--no-warnings $load" "$(node_options work "$tmp/set-environment-queue" --no-warnings)"
check "work login shell in a session that has it" "$load" "$(node_options work "$tmp/set-environment-queue" "$load")"
check "personal login shell has no queue" unset "$(node_options personal "$tmp/set-environment-queue")"
check "root login shell has no queue" unset "$(node_options root "$tmp/set-environment-queue")"
rm "$tmp/preload.js"
check "work login shell without the queue's file" unset "$(node_options work "$tmp/set-environment-queue")"
check "work Orca server has no NODE_OPTIONS" null "$(jq -r '.server.work.NODE_OPTIONS' "$tmp/env.json")"

# The activation script, run on a temporary folder: a second run, as on the next
# rebuild, replaces the files, and Node can load what it installed.
jq -r .install "$tmp/env.json" | sed "s#/var/lib/fleet#$tmp/lib#g" >"$tmp/install"
bash -e "$tmp/install"
echo broken >"$tmp/lib/vitest-queue/preload.js"
bash -e "$tmp/install"
check "the files installed" "preload.js vitest-queue.js" "$(cd "$tmp/lib/vitest-queue" && find . -type f -printf "%f\n" | sort | paste -sd " ")"
for f in preload.js vitest-queue.js; do
  check "$f as in the repository" same "$(cmp -s "nix/vitest-queue/$f" "$tmp/lib/vitest-queue/$f" && echo same)"
done

# An unchanged file stays the same file: node --watch restarts when one it
# loaded is replaced.
files() { stat -c '%n %i %y' "$tmp/lib/vitest-queue/"*.js; }
before=$(files)
bash -e "$tmp/install"
check "unchanged files are left alone" "$before" "$(files)"

# A failed copy, as on a full disk, keeps the old files and counts as a failure,
# through the ERR trap that NixOS sets around the snippets. Without the line that
# makes the folders: that one failing would be counted by itself.
for f in preload.js vitest-queue.js; do echo old >"$tmp/lib/vitest-queue/$f"; done
mkdir "$tmp/bin"
printf '#!/bin/sh\necho "install: No space left on device" >&2\nexit 1\n' >"$tmp/bin/install"
chmod +x "$tmp/bin/install"
{ echo "status=0; trap 'status=1' ERR"; sed '/^install -d /d' "$tmp/install"; echo 'echo "status $status"'; } >"$tmp/install-trap"
check "a failed copy is counted" "status 1" "$(PATH="$tmp/bin:$PATH" bash "$tmp/install-trap" 2>/dev/null)"
check "a failed copy keeps the old files" "old old" "$(cd "$tmp/lib/vitest-queue" && cat preload.js vitest-queue.js | paste -sd " ")"

exit "$fail"
