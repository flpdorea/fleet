#!/usr/bin/env bash
# Checks that a context's env (homes/contexts.nix) reaches that context only:
# its login shells, which is also where Orca takes the environment of its
# terminals and agents from, and its Orca server. It evaluates the CI machine
# and builds nothing. The expected value is the one in homes/contexts.nix.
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
  contexts = builtins.fromJSON c.environment.etc."fleet/contexts.json".text;
}' >"$tmp/env.json"
jq -r .login "$tmp/env.json" >"$tmp/set-environment"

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

exit "$fail"
