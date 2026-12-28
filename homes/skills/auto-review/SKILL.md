---
name: auto-review
description: After finishing a worthwhile implementation, start a second Claude agent through Orca orchestration to check that the change is correct, matches the request and survives attempts to break it by running it, wait for its findings, fix the valid ones, then report. Use automatically, without being asked, once a non-trivial code change is done and before telling the user it is finished or marking its PR ready; also when the user asks for an automatic, independent or second-agent review. Skip for docs-only, config-only or trivial changes.
---

# Auto review

A fresh agent that did not write the code reads it, and runs it, without your assumptions. Run it through Orca orchestration so the review is a real, supervised Orca worker the user can see, not an in-process subagent.

## When it is worth it

Run it when the change adds or changes behavior: new features, bug fixes, refactors, scripts, Nix modules, anything with logic that can be wrong. Skip it, and say nothing about it, for docs-only changes, comment or formatting fixes, version bumps, one-line config tweaks, or when the user said not to review. Skip it too when the work is not in an Orca workspace (`orca status --json` fails or shows no Orca runtime); mention in one line that the review was skipped and why.

Run it once per implementation, not after every fix it triggers.

## Steps

1. **Verify and commit first.** Finish the `verify` skill, so the reviewer looks for what you missed rather than what you skipped. Commit the finished work on its branch (the global git rules allow it), so the reviewer sees a stable diff. Note the base: usually `origin/<default branch>`.
2. **Load the guide.** Follow the `orchestration` skill: resolve the CLI and run `ORCA skills get orchestration`. Use that guide's commands and flags over anything here if they differ.
3. **Start the reviewer.** Create a Run and one worker in the current worktree:

   ```text
   ORCA orchestration run-create --objective "Review <branch>" --json
   ORCA orchestration worker-start --worktree current --agent claude --task-title "Review <branch>" --spec "<spec>" --json
   ```

   Don't pass `--model` or `--effort` unless the user named them. The spec must be self-contained:
   - **Target:** the repository path, branch, and the diff `git diff <base>...HEAD`.
   - **Request:** what was asked, in the words of the ticket or the user, with the ticket's number and acceptance criteria, and the decisions made since. Not your opinion of the change, and not where you think it is weak. Leave out secrets and anything private the reviewer doesn't need.
   - **Questions**, answered separately, so that a pass on one doesn't hide a failure on another:
     1. *Is it correct?* Bugs, security problems, missed edge cases, conventions of the surrounding code and of the project's `CODING_STANDARDS.md` if there is one, and tests that would pass even if the code were wrong.
     2. *Does it match the request?* Go through the request item by item: done, partly done, missing, or done differently. Also name what was added without being asked for.
     3. *Can you break it by running it?* Run it, don't only read it: the main path once, then the inputs, orders and failures the author probably didn't try. If it can't be run, say why.
   - **Constraints:** the current worktree is read-only: no edits, commits or pushes, and leave the PR alone. Run things in a scratch copy, `git worktree add --detach ~/.cache/auto-review/<slug>-run <commit>` (if a crashed review left one there, remove it first), on fake data, never against production or an outside service; stop what you started and remove the copy at the end with `git worktree remove --force`. Ignore style nits a formatter would catch.
   - **Acceptance:** write the report to `~/.cache/auto-review/<slug>.md`, where `<slug>` is `<repository>-<branch>` with `/` replaced by `-`; fill it in before sending the spec. The folder is per user, since contexts share `/tmp`. It has one section per question: findings with file:line, the problem, a concrete failure scenario and severity; for question 2, the list of items; for question 3, what was run and what happened. Write "No findings" where there are none. Then send `worker_done` with `--report-path` pointing to that file.
4. **Wait.** Use the guide's `check --wait` loop for `worker_done`, `escalation` and `question`. Answer questions; a timeout is a checkpoint, not a failure. Don't start other edits in the same files while waiting.
5. **Settle.** Read the report, then `worker-release` the reviewer and acknowledge the delivery, as the guide's completion accounting says. `ok: true` doesn't mean the terminal closed: read the release receipt's `result.state`, not just `ok`, so don't filter its output down to `.ok`.
   - `released` or `already_released`: done.
   - `retained` (usually `reason: user_takeover`, when the user looked at or typed in the reviewer's terminal): Orca keeps it open on purpose. The reviewer is read-only and has already sent `worker_done`, so close it yourself: `ORCA terminal close --terminal <agentTerminalHandle> --tab --json`, with the handle from `worker-show --dispatch <dispatch_id>`. Skip this only if the user said to keep it.
   - `release_pending` or `release_unknown`: follow the receipt's recovery action.

   Then `worker-list --run <run_id> --terminal-state reclaimable --json` must return no workers.
6. **Act on findings.** Check each one against the code yourself; the reviewer can be wrong. Something missing from the request is a finding like any other; something added beyond it comes out, unless the change needs it. Fix the real ones in a new commit and push it. Run the affected `verify` checks again. Don't run a second review for those fixes unless they were large.
7. **Report.** In your final reply, say in a line or two what the review found, on each of the three questions, and what you fixed or rejected, with a reason for each rejection.
