---
name: ci-triage
description: Decide whether a failed CI check is flaky or a real failure, with evidence from logs, reruns and history, and keep the project's list of flaky checks. Use whenever a crew guardian is woken by a failed check or asked why CI is red.
---

# CI triage

1. **Read the failure.** `gh run view <run-id> --log-failed`: the failing step and its shortest decisive error line.
2. **Check history.** `gh run list --workflow <workflow> --limit 20`: did the same job fail on other commits, or on the default branch? Search memory/flaky-checks.md for the job.
3. **Relate it to the change.** `gh pr diff` or the commit's diff: does the failing code path or test touch what changed?
4. **Decide:**
   - Real: the failure follows from the change, or reproduces on rerun. Report the cause and the likely file:line.
   - Flaky: unrelated to the change, with a history of the same intermittent failure. Rerun the failed jobs once (`gh run rerun <run-id> --failed`); a second failure is not flaky.
   - Infrastructure: runner, quota, outage, expired secret. Report it as such; it is the owner's.
5. **Record.** Add or update the job in memory/flaky-checks.md (job, symptom, dates seen). Put the verdict and evidence on the item.
6. **Propose, don't fix.** A fix worker starts only after the owner's yes, and its spec tells it to read the crew file your SOUL.md names and follow it.
