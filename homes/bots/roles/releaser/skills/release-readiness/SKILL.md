---
name: release-readiness
description: Report whether a project is ready to release, from failing checks on the default branch, pull requests waiting for review, open blockers, what changed since the last release, and what a rollback could not undo. Use on the releaser's weekday run and when the owner asks whether to release.
---

# Release readiness

1. **Last release:** `gh release list --limit 1` and its tag. If it is newer than your last report and the crew has an operator, tell it what changed and what to watch (`orca orchestration send --to "bot:<name>" --type question --subject 'New release'`, asking it to watch). Then the commits since (`git log <tag>..origin/<default> --oneline` in the checkout, after `git fetch`).
2. **Default branch health:** `gh run list --branch <default> --limit 5`. Any red run is a blocker, with its job and error line.
3. **In flight:** pull requests ready for review or approved but not merged (`gh pr list --search "review:required"` and `--search "review:approved"`), and issues or pull requests labelled as release blockers.
4. **Changelog:** does the changelog or release draft cover every user-facing change since the tag, and does the next version follow the project's rules (breaking, feature, fix)?
5. **Can it be undone?** Name what the release changes that a rollback would not undo (migrations, data, messages sent), and, if the project has feature flags, which ones it adds and their state at release. A user-facing change that is risky and has no flag or rollback is a blocker for the owner to accept.
6. **Verdict:** ready, ready after N things, or not ready, with the list. Compare with your last report in memory and report only the difference; record today's state there.
