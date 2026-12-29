'use strict';
// Lets at most vitestSlots (homes/contexts.nix) vitest runs of a context go at
// once. preload.js loads it into a vitest command before vitest itself, and it
// keeps the process here until a slot is free. See docs/configuration.md.
//
// A slot is a file locked with flock. The kernel drops the lock when the
// process that holds it ends, however it ends, so no slot can stay taken by a
// killed run, a reused process id or a reboot, and what is in the file does
// not matter. Node has no flock of its own: the flock command locks a file
// this process opened, and the lock stays with the open file.
//
// Any error lets the run start. Written for old Node versions too.

var fs = require('fs');

var test = JSON.parse(process.env.FLEET_VITEST_QUEUE_TEST || '{}'); // tests/vitest-queue.sh
var MINUTE = 60 * 1000;
var limitMs = test.limitMs || 30 * MINUTE;
var noticeMs = test.noticeMs || MINUTE;
var pollMs = test.pollMs || 1000;
var contextsFile = test.contexts || '/etc/fleet/contexts.json';

function say(text) {
  try {
    fs.writeSync(2, 'fleet: ' + text + '\n');
  } catch (e) {}
}

function seconds(ms) {
  return ms < MINUTE ? Math.round(ms / 1000) + ' s' : Math.round(ms / MINUTE) + ' min';
}

// Whether this command runs tests once and ends, as vitest 0.34 to 5 decide
// it. In doubt it does not: a watcher would keep its slot until it is closed.
function runsOnce(args) {
  var end = args.indexOf('--');
  if (end !== -1) args = args.slice(0, end);
  var command = '';
  var watch = null;
  for (var i = 0; i < args.length; i++) {
    var arg = args[i];
    if (arg[0] !== '-') {
      // The first word is the command, unless it may be an option's value.
      if (!command && /^(run|related|bench|typecheck|watch|dev|list|init|doctor|complete)$/.test(arg)) command = arg;
      else if (!command && (i === 0 || args[i - 1][0] !== '-')) command = 'filter';
      continue;
    }
    var name = arg.replace(/=.*/, '').replace(/-/g, '').toLowerCase();
    var on = !/=(false|0)$/.test(arg);
    if (/^(h|help|v|version|standalone|clearcache|listtags|mergereports)$/.test(name) && on) return false;
    if (name === 'w' || name === 'watch') watch = on;
    if (name === 'nowatch' || (name === 'run' && on && watch === null)) watch = false;
  }
  if (/^(watch|dev|list|init|doctor|complete)$/.test(command)) return false;
  if (watch !== null) return !watch;
  if (command === 'run') return true;
  // Left to itself, vitest watches in a terminal, unless in CI.
  var ci = process.env.CI;
  return !require('tty').isatty(0) || Boolean(ci && ci !== 'false' && ci !== '0');
}

// When a process started, in clock ticks since boot: with its id, that names
// one process. Empty when there is no such process.
function startTime(pid) {
  try {
    var stat = fs.readFileSync('/proc/' + pid + '/stat', 'utf8');
    return stat.slice(stat.lastIndexOf(')') + 2).split(' ')[19];
  } catch (e) {
    return '';
  }
}

// Whether the run that set the marker this process inherited still goes. A
// marker that outlived its run, in a server the tests left behind, is ignored.
function insideRun() {
  var marker = /^(\d+):(\d*)$/.exec(process.env.FLEET_VITEST_RUN || '');
  return Boolean(marker) && startTime(marker[1]) === marker[2];
}

// Read again on every try, so that turning the queue off also works for runs
// that wait and for sessions that are open.
function slotCount() {
  var text;
  try {
    text = fs.readFileSync(contextsFile, 'utf8');
  } catch (e) {
    return 0;
  }
  var contexts = JSON.parse(text);
  var uid = process.getuid();
  for (var name in contexts) {
    var context = contexts[name];
    if (context && context.uid === uid) {
      var n = context.vitestSlots;
      return typeof n === 'number' && n % 1 === 0 && n > 0 && n <= 64 ? n : 0;
    }
  }
  return 0;
}

// Takes a free slot and keeps it for as long as this process lives.
function takeSlot(count) {
  var dir = test.dir || '/run/user/' + process.getuid() + '/fleet-vitest-queue';
  var flock = test.flock || '/run/current-system/sw/bin/flock';
  if (!test.flock && !fs.existsSync(flock)) flock = 'flock';
  try {
    fs.mkdirSync(dir, 448); // 0700
  } catch (e) {
    if (e.code !== 'EEXIST') throw e;
  }
  for (var i = 1; i <= count; i++) {
    var fd = fs.openSync(dir + '/slot-' + i, 'a', 384); // 0600
    var result = require('child_process').spawnSync(flock, ['-n', '3'], {
      stdio: ['ignore', 'ignore', 'ignore', fd],
      env: { PATH: process.env.PATH },
      timeout: 10000,
    });
    if (result.status === 0) return true;
    fs.closeSync(fd);
    if (result.status !== 1) throw result.error || new Error('flock failed (' + (result.signal || result.status) + ')');
  }
  return false;
}

function sleep(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

function wait() {
  var began = process.hrtime();
  var waited = 0;
  var said = -1;
  for (;;) {
    var count = slotCount();
    if (!count) return;
    if (takeSlot(count)) {
      if (said >= 0) say('a slot is free after ' + seconds(waited) + ', starting vitest');
      return;
    }
    var t = process.hrtime(began);
    waited = t[0] * 1000 + t[1] / 1e6;
    if (waited >= limitMs) {
      say('no slot after ' + seconds(waited) + ', starting anyway');
      return;
    }
    if (said < 0) {
      say('waiting for a slot: ' + count + ' vitest runs at once is the limit here (FLEET_VITEST_QUEUE=off skips the queue)');
      said = 0;
    } else if (waited - said >= noticeMs) {
      say('still waiting for a slot after ' + seconds(waited));
      said = waited;
    }
    sleep(Math.min(pollMs, limitMs - waited));
  }
}

if (
  !/^(off|0|false|no)$/i.test(process.env.FLEET_VITEST_QUEUE || '') &&
  runsOnce(process.argv.slice(2)) &&
  !insideRun()
) {
  try {
    wait();
  } catch (e) {
    say('starting vitest without the queue: ' + (e && e.message));
  }
  // The processes this run starts don't queue: the run would wait for itself.
  process.env.FLEET_VITEST_RUN = process.pid + ':' + startTime(process.pid);
}
