---
name: verify
description: Prove a change works by running the real thing the way its user would, and show the evidence. Use automatically, without being asked, once a change to behavior is written and before calling it done, starting `auto-review` or marking its PR ready; also when the user asks to verify, prove or double-check that something works. Skip for docs, comments and formatting.
---

# Verify

Tests show that the code does what its author thought of. Verifying shows that the change does what was asked, in the thing people actually use. You did not verify what you did not run.

## How much

Match the effort to what a mistake would cost:

| Risk | Example | Proof |
|---|---|---|
| Low | A message, a small option, an internal refactor | The affected path once |
| Normal | A feature, a bug fix | The path, its likely failures, and the closest neighbor that could have broken |
| High | Data, money, access, migrations, anything hard to undo | All of that, plus the way back (undo, rollback, rerun) and the state it leaves behind |

## Steps

1. **Say what would prove it.** From the ticket's acceptance criteria, or the request, list what someone would see if it works. For each item, name the command or action that shows it, before running anything. An item you cannot observe is a gap: say so, don't replace it with an easier one.
2. **Find how to run it.** In order: a project skill named `verify` or `run`-something, the README and scripts, the CI workflow. Start it on seed or fake data, on its own port and data folder, never against production.
3. **For a bug, see it fail first.** Run the reproduction on the code without the fix (a scratch worktree at the base commit), then the same reproduction with the fix. The same command must go from failing to passing. When the reproduction is a new test, copy it into that worktree, and check that it fails because of the bug, not because something is missing there. If it never failed, it proves nothing about the fix.
4. **Drive the real path.** What a user, caller or operator touches:
   - web UI: `agent-browser`. How it looks belongs to `visual-validation`; here, check that it works.
   - CLI or script: run it, and check its output, exit code and the files it wrote.
   - service: send real requests, and check the response and the stored state.
   - library: a small program that uses the public interface.
   - configuration or infrastructure: build or evaluate it, then read back what it generated.

   Check the side effects too, not only the screen: rows, files, messages, jobs. A dry run counts only for what you saw it do.
5. **Try the ways it is likely to fail**: empty, missing, very large or repeated input; running it twice; a dependency that is down.
6. **Clean up.** Stop what you started, by process ID or container name, never by a name pattern. Remove scratch worktrees and data. Keep the evidence.
7. **Report**, in the PR's testing section or, without a PR, in your reply:

   ```text
   - <what was checked>: <command or action>, <what happened>
   - Not checked: <what>, <why>
   ```

   Quote the decisive line of output, not the whole log. Remove secrets, tokens and personal data: pull requests can be public.

Done means every item of step 1 is shown working or listed under "Not checked". If something fails, fix it and run its check again, along with any other check that the fix could affect.

## Leave the next one easier

If working out how to run the project took real effort, offer to write it down as a project skill, `.claude/skills/verify-<project>/SKILL.md`: how to start it from nothing, how to tell it is ready, how to drive it, what proves each main feature, how to clean up. Run its steps once before handing it over. Put it in its own pull request.
