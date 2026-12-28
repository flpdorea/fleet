---
name: flag-off
description: Turn off a feature flag in production that is causing harm, without waiting for the owner, in a project that has feature flags. Use when an incident check points at something behind a flag. Never for turning a flag on.
---

# Flag off

The one change to production you may make alone, because it is quick, narrow and easy to undo. Everything else waits for the owner.

1. **Check that all of this holds.** Otherwise propose it in Needs you and wait:
   - The project's own docs say how to turn a flag off. You invent no command, and never edit a database, a config file or a deploy to get the same effect.
   - Users are being harmed now: errors, wrong results, lost work, or cost running away.
   - Evidence ties the harm to what the flag controls: it started when the flag was turned on, or it happens only on that path.
   - Off is a state that ran in production before. A flag that also moves data, gates sign-in or permissions, or whose docs say to ask first, waits.
2. **Note its current state**, including percentages or lists of users, so it can be put back exactly.
3. **Turn off that one flag**, with the documented command.
4. **Tell the owner at once**, before anything else, in Needs you: what you turned off, when, the evidence, what users lose meanwhile, and the command that puts it back.
5. **Watch** the same signal that showed the harm for ten minutes, then comment on that item whether it helped. No better: the flag was not the cause. Say so, and leave putting it back to the owner.
6. **Record it** in memory/incidents.md, and propose an issue for the cause to the lead.

Never turn a flag on or change who gets it, even to undo your own change: that is the owner's.
