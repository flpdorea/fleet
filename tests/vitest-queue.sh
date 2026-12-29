#!/usr/bin/env bash
# Runs the vitest queue (nix/vitest-queue/) in real Node processes, loaded
# through NODE_OPTIONS as in a context that has it. A stand-in takes vitest's
# place: a package with the same file names that starts, waits until the test
# lets it go, and ends. Every wait is short; nothing leaves a temporary folder.
#
#   tests/vitest-queue.sh
#
# Needs Linux, node (18 or later) with npm, git, flock and script.
set -euo pipefail

src=${FLEET_VITEST_QUEUE_SRC:-$(cd "$(dirname "$0")/.." && pwd)/nix/vitest-queue}
tmp=$(mktemp -d)
cleanup() {
  touch "$tmp/go-all"
  # shellcheck disable=SC2046
  kill $(jobs -p) 2>/dev/null || true
  wait 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT
fail=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1" >&2; fail=1; }
check() { # <what> <expected> <actual>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$2', got '$3'"; fi
}

# --- a project with the stand-in, and the queue as it is installed ---
mkdir -p "$tmp/p/node_modules/vitest" "$tmp/p/node_modules/.bin" "$tmp/home"
cat >"$tmp/p/node_modules/vitest/vitest.mjs" <<'JS'
#!/usr/bin/env node
import fs from 'node:fs';
import { spawnSync } from 'node:child_process';
const { T, TAG } = process.env;
fs.appendFileSync(`${T}/log`, `start ${TAG}\n`);
console.log(`out ${TAG}`);
if (process.env.NEST) {
  const env = { ...process.env, TAG: `${TAG}-nested`, NEST: '' };
  spawnSync(process.execPath, [process.argv[1], 'run'], { env, stdio: 'inherit' });
}
const go = () => ['all', TAG].some((t) => fs.existsSync(`${T}/go-${t}`));
while (!go()) await new Promise((r) => setTimeout(r, 30));
fs.appendFileSync(`${T}/log`, `end ${TAG}\n`);
JS
chmod +x "$tmp/p/node_modules/vitest/vitest.mjs"
ln -s ../vitest/vitest.mjs "$tmp/p/node_modules/.bin/vitest"
echo '{"name":"vitest","version":"9.9.9","bin":"./vitest.mjs"}' >"$tmp/p/node_modules/vitest/package.json"
echo '{"name":"p","private":true,"scripts":{"test":"vitest run"},"devDependencies":{"vitest":"9.9.9"}}' >"$tmp/p/package.json"
vitest=$tmp/p/node_modules/vitest/vitest.mjs
git init -q "$tmp/p"
git init -q --bare "$tmp/remote"
git -C "$tmp/p" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m one
printf '#!/bin/sh\nexec npx vitest run\n' >"$tmp/p/.git/hooks/pre-push"
chmod +x "$tmp/p/.git/hooks/pre-push"

version() { echo "{\"name\":\"vitest\",\"version\":\"$1\",\"bin\":\"./vitest.mjs\"}" >"$tmp/p/node_modules/vitest/package.json"; }

install_queue() { rm -rf "$tmp/q"; cp -r "$src" "$tmp/q"; }
install_queue
slots() { echo "{\"a\":{\"uid\":$(($(id -u) + 1)),\"vitestSlots\":9},\"b\":{\"uid\":$(id -u),\"vitestSlots\":$1}}" >"$tmp/contexts.json"; }
slots 2

unset CI AI_AGENT CLAUDECODE CLAUDE_CODE VITEST FLEET_VITEST_QUEUE FLEET_VITEST_RUN
export T=$tmp HOME=$tmp/home npm_config_update_notifier=false npm_config_cache=$tmp/npm
limit=60000 notice=60000 slot_dir=$tmp/slots flock=
queue_env() {
  export NODE_OPTIONS="--require $tmp/q/preload.js"
  export FLEET_VITEST_QUEUE_TEST="{\"contexts\":\"$tmp/contexts.json\",\"dir\":\"$slot_dir\",\"limitMs\":$limit,\"noticeMs\":$notice,\"pollMs\":50${flock:+,\"flock\":\"$flock\"}}"
}

# bg <tag> <command...>: runs it in the project; its pid is in $pid.
bg() {
  local tag=$1
  shift
  (queue_env; export TAG=$tag; cd "$tmp/p"; exec "$@") >"$tmp/$tag.out" 2>"$tmp/$tag.err" </dev/null &
  pid=$!
}
has() { grep -qs -- "$2" "$tmp/$1"; }
until_has() { # <file> <text>: 0 once the text is there, 1 after 10 s
  local i
  for ((i = 0; i < 200; i++)); do has "$1" "$2" && return 0; sleep 0.05; done
  return 1
}
starts() { if until_has log "^start $2\$"; then ok "$1"; else bad "$1: did not start"; cat "$tmp/$2.err" >&2; fi; }
waits() {
  local i
  for ((i = 0; i < 200; i++)); do
    if has "$2.err" "waiting for a slot" || has log "^start $2\$"; then break; fi
    sleep 0.05
  done
  if has "$2.err" "waiting for a slot" && ! has log "^start $2\$"; then ok "$1"; else bad "$1: did not wait"; fi
}
go() { touch "$tmp/go-$1"; }
fill() { # both slots taken by runs a and b
  bg a node "$vitest" run; a=$pid
  bg b node "$vitest" run
  until_has log '^start a$' && until_has log '^start b$' || bad "two runs start at once"
}
reset() { # everything of the case before has ended
  go all
  wait 2>/dev/null || true
  rm -f "$tmp"/go-* "$tmp"/log "$tmp"/*.err "$tmp"/*.out
  touch "$tmp/log"
}
reset

# --- 1. a third run waits, however it is started ---
third() { # <name> <command...>
  local name=$1
  shift
  fill
  bg c "$@"
  waits "$name: a third run waits" c
  check "$name: nothing on stdout while it waits" "" "$(grep 'fleet' "$tmp/c.out" || true)"
  go a
  starts "$name: it starts when one ends" c
  has log '^end b$' && bad "$name: the other run was still going"
  reset
}
third npx npx vitest run
third "package script" npm test
third "direct path" ./node_modules/vitest/vitest.mjs run
third "git hook" git push -q "$tmp/remote" HEAD:refs/heads/x

fill
bg c node "$vitest" run
waits "SIGKILL: a third run waits" c
kill -KILL "$a"
starts "SIGKILL: the slot of a killed run is free" c
reset

fill
for sig in TERM INT; do
  # A background job of a script ignores SIGINT; env gives it back.
  bg "gives-up-$sig" env --default-signal=INT node "$vitest" run
  waits "SIG$sig: a third run waits" "gives-up-$sig"
  kill "-$sig" "$pid"
  status=0; wait "$pid" || status=$?
  check "SIG$sig: a waiting run ends at once" "$([ $sig = TERM ] && echo 143 || echo 130)" "$status"
done
bg c node "$vitest" run
waits "a run that gave up leaves the queue as it was" c
go a
starts "and the next one gets the slot" c
reset

fill
limit=1500 notice=400
bg c node "$vitest" run
limit=60000 notice=60000
waits "time limit: a third run waits" c
starts "time limit: it starts anyway" c
if has c.err 'still waiting'; then ok "time limit: it says that it still waits"; else bad "time limit: no reminder"; fi
if has c.err 'starting anyway'; then ok "time limit: it says that it starts anyway"; else bad "time limit: does not say so"; fi
reset

# Many at the same moment: never more than two at once.
for i in 1 2 3 4 5 6 7 8; do bg "m$i" node "$vitest" run; done
until_has log '^start' || true
sleep 1
check "eight at the same moment: two start" 2 "$(grep -c '^start' "$tmp/log")"
reset

# --- 2. what must not be held up ---
fill
free() { # <what> <command...>: starts with both slots taken, and says nothing
  local what=$1
  shift
  bg f "$@"
  if until_has log '^start f$' && [ ! -s "$tmp/f.err" ]; then ok "not held up: $what"; else bad "held up: $what: $(cat "$tmp/f.err")"; fi
  go f
  wait "$pid" 2>/dev/null || true
  rm -f "$tmp/go-f"
  sed -i '/ f$/d' "$tmp/log"
}
free "vitest watch" node "$vitest" watch
free "vitest dev" node "$vitest" dev
free "vitest --watch" node "$vitest" --watch
free "vitest run --watch" node "$vitest" run --watch
free "vitest -w" node "$vitest" -w
free "vitest list" node "$vitest" list
free "vitest --config x list" node "$vitest" --config x list
free "vitest --version" node "$vitest" --version
free "vitest run --help" node "$vitest" run --help
free "vitest -t run in a terminal" script -qec "node '$vitest' -t run 2>'$tmp/f.err'" /dev/null
free "vitest in a terminal" script -qec "node '$vitest' 2>'$tmp/f.err'" /dev/null
free "vitest watch -t run" node "$vitest" watch -t run
free "vitest --mode run dev" node "$vitest" --mode run dev
free "vitest list --project run" node "$vitest" list --project run
free "vitest --changed --watch" node "$vitest" --changed --watch
free "vitest --run list" node "$vitest" --run list
for option in --standalone --clearCache --listTags --mergeReports; do free "vitest run $option" node "$vitest" run "$option"; done
version 2.1.9
free "vitest 2 without a terminal, which watches" node "$vitest"
version 3.1.1
free "vitest 3.1.1 without a terminal, which watches" node "$vitest"
version 4.0.18
free "vitest 4.0 in an agent's terminal" script -qec "CLAUDECODE=1 node '$vitest' 2>'$tmp/f.err'" /dev/null
version 9.9.9
free "node -e with vitest as an argument" node -e "require('fs').appendFileSync('$tmp/log', 'start f\n')" "$vitest" run
free "FLEET_VITEST_QUEUE=off" env FLEET_VITEST_QUEUE=off node "$vitest" run

held() { # <what> <command...>: waits with both slots taken
  local what=$1
  shift
  bg h "$@"
  waits "$what" h
  kill "$pid"; wait "$pid" 2>/dev/null || true
  rm -f "$tmp/h.err"
}
held "held: vitest without a terminal" node "$vitest"
held "held: vitest related" node "$vitest" related src/a.js --run
held "held: vitest bench" node "$vitest" bench
held "held: vitest --watch=false" node "$vitest" --watch=false
held "held: vitest --no-watch" node "$vitest" --no-watch
held "held: vitest --config x run" node "$vitest" --config x run
held "held: vitest --mode dev run" node "$vitest" --mode dev run
held "held: vitest --mode dev" node "$vitest" --mode dev
held "held: vitest --coverage.provider v8 --coverage.enabled run" node "$vitest" --coverage.provider v8 --coverage.enabled run
held "held: vitest --project list --run" node "$vitest" --project list --run
held "held: vitest --run --watch, which runs once" node "$vitest" --run --watch
held "held: vitest --coverage run dev" node "$vitest" --coverage run dev
version 2.1.9
held "held: vitest 2 in CI" env CI=true node "$vitest"
version 3.1.2
held "held: vitest 3.1.2 without a terminal" node "$vitest"
echo '{' >"$tmp/p/node_modules/vitest/package.json"
held "held: a vitest of unknown version without a terminal" node "$vitest"
version 9.9.9
held "held: a filter named like a command" node "$vitest" run watch
held "held: a leaked marker of a run that is gone" env FLEET_VITEST_RUN=999999999:1 node "$vitest" run
held "held: a leaked marker with a reused process id" env FLEET_VITEST_RUN=$$:1 node "$vitest" run
for how in "node '$vitest' run" "node '$vitest' --changed --run" "CI=true node '$vitest'" "CLAUDECODE=1 node '$vitest'"; do
  bg h script -qec "$how 2>'$tmp/h.err'" /dev/null
  waits "held in a terminal: ${how//"$tmp/p/node_modules/vitest/"/}" h
  kill "$pid"; wait "$pid" 2>/dev/null || true
  rm -f "$tmp/h.err"
done
reset

slots 1
NEST=1 bg n node "$vitest" run
starts "a vitest inside a run that has a slot starts" n-nested
check "and says nothing" "" "$(cat "$tmp/n.err")"
reset
slots 2

# Other Node programs run as they would without the queue, also while it is full.
fill
same() { # <what> <command...>
  local what=$1 with without a_status=0 b_status=0
  shift
  without=$(cd "$tmp/p" && unset NODE_OPTIONS && "$@" 2>&1 </dev/null | sort) || a_status=$?
  with=$(queue_env; cd "$tmp/p" && "$@" 2>&1 </dev/null | sort) || b_status=$?
  check "same as without: $what" "$a_status $without" "$b_status $with"
}
cat >"$tmp/p/worker.cjs" <<'JS'
const { Worker, isMainThread } = require('worker_threads');
if (isMainThread) {
  new Worker(__filename).on('exit', (c) => console.log('worker exit', c));
  new Worker(__dirname + '/node_modules/vitest/dist-worker.cjs').on('exit', (c) => console.log('vitest worker exit', c));
  require('child_process').fork(__dirname + '/node_modules/vitest/dist-worker.cjs');
} else console.log('in the worker', process.argv.length);
JS
echo '0' >"$tmp/p/node_modules/vitest/dist-worker.cjs"
echo 'export const x = await Promise.resolve(1); console.log(x, process.argv.length, process.execArgv.length)' >"$tmp/p/esm.mjs"
same "node -p" node -p 'Object.keys(require.cache).length + process.argv.length'
same "an ES module" node esm.mjs a b
same "worker threads and forks, vitest's own included" node worker.cjs
same "a program from stdin" node -
same "an error and its exit code" node -e 'process.exit(3)'
echo "require('node:test')('t', () => {})" >"$tmp/p/t.cjs"
coverage() { # its exit code only: the times and the table differ
  local status=0
  node --test --experimental-test-coverage --test-coverage-lines=100 --test-coverage-branches=100 t.cjs >/dev/null 2>&1 || status=$?
  echo "exit $status"
}
same "node --test with coverage thresholds" coverage
same "npm" npm --version
same "a script with vitest in its name" node -e 0 /x/vitest/other.mjs
reset

# --- 3. a queue that is broken or gone ---
# broken <what>: with the queue as it is now, a vitest run and another program start.
broken() {
  local what=$1 out status=0
  go x
  out=$(queue_env; cd "$tmp/p"; timeout 20 node -p 1 2>&1) || status=$?
  check "$what: another program runs" "0 1" "$status $out"
  status=0
  out=$(queue_env; export TAG=x; cd "$tmp/p"; timeout 20 node "$vitest" run 2>/dev/null) || status=$?
  check "$what: vitest runs" "0 out x" "$status $out"
  if [ -n "${2:-}" ]; then
    out=$(queue_env; export TAG=x; cd "$tmp/p"; timeout 20 node "$vitest" run 2>&1 >/dev/null) || true
    case $out in *"$2"*) ok "$what: it says so" ;; *) bad "$what: says '$out'" ;; esac
  fi
  rm -f "$tmp/go-x"
}
fill
echo 'this is not JavaScript (' >"$tmp/q/vitest-queue.js"; broken "a syntax error in the queue"
echo 'throw new Error("no")' >"$tmp/q/vitest-queue.js"; broken "an exception in the queue"
echo 'throw null' >"$tmp/q/vitest-queue.js"; broken "a thrown null"
rm "$tmp/q/vitest-queue.js"; broken "no queue file"
install_queue
rm "$tmp/contexts.json"; broken "no contexts file"
echo '{"b":' >"$tmp/contexts.json"; broken "a cut contexts file" "without the queue"
echo '[null,3,{"uid":null}]' >"$tmp/contexts.json"; broken "another contexts file"
for n in 0 -1 1.5 '"2"' null 1e9; do slots "$n"; broken "vitestSlots $n"; done
slots 2
slot_dir=/proc/no; broken "a slot folder that can't be made" "without the queue"
slot_dir=$tmp/contexts.json; broken "a file in place of the slot folder" "without the queue"
mkdir -p "$tmp/dirs/slot-1" "$tmp/dirs/slot-2"
slot_dir=$tmp/dirs; broken "folders in place of the slot files" "without the queue"
if [ "$(id -u)" != 0 ]; then
  mkdir -m 500 "$tmp/ro"; slot_dir=$tmp/ro; broken "a read-only slot folder" "without the queue"
fi
slot_dir=$tmp/slots
flock=/nowhere/flock; broken "no flock" "without the queue"
printf '#!/bin/sh\nexit 65\n' >"$tmp/flock"; chmod +x "$tmp/flock"
flock=$tmp/flock; broken "a flock that fails" "without the queue"
flock=
reset

head -c 4096 /dev/urandom >"$tmp/slots/slot-1"
echo 'pid 1' >"$tmp/slots/slot-2"
fill
bg c node "$vitest" run
waits "garbage in the slot files: a third run still waits" c
# Turned off while a run waits: it goes on at once, and new ones don't wait.
slots 0
starts "turned off: a waiting run starts" c
go d
bg d node "$vitest" run
starts "turned off: a new run starts" d
reset
slots 2

fill
rm -rf "$tmp/slots"
bg c node "$vitest" run
starts "a slot folder removed under two runs: the next one starts" c
reset

[ "$fail" = 0 ] && echo "all passed"
exit "$fail"
