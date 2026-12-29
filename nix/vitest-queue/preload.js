/* node:coverage disable */ // or node --test counts these lines in a project's coverage
'use strict';
// Loaded into every Node process of a context with vitestSlots, through
// NODE_OPTIONS=--require (nix/module.nix). So it must work in every Node
// version, and nothing here may fail, print or take time: it only looks at
// the name of the program, and hands a vitest command to vitest-queue.js next
// to it. A fault in that file ends in the catch, and the program starts.
try {
  delete require.cache[__filename];
  if (/[\\/](bin|\.bin)[\\/]vitest$|[\\/]vitest[\\/]vitest\.mjs$/.test(process.argv[1])) {
    require('./vitest-queue.js');
  }
} catch (e) {}
