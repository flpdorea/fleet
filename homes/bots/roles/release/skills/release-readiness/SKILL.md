---
name: release-readiness
description: Report whether a project is ready to release: failing checks on the default branch, pull requests waiting for review, open blockers, and what changed since the last release. Use on the release bot's weekday run and when the owner asks whether to release.
---

# Release readiness

1. **Last release:** `gh release list --limit 1` and its tag; the commits since (`git log <tag>..origin/<default> --oneline` in the checkout, after `git fetch`).
2. **Default branch health:** `gh run list --branch <default> --limit 5`. Any red run is a blocker, with its job and error line.
3. **In flight:** pull requests ready for review or approved but not merged (`gh pr list --search "review:required"` and `--search "review:approved"`), and issues or pull requests labelled as release blockers.
4. **Changelog:** does the changelog or release draft cover every user-facing change since the tag, and does the next version follow the project's rules (breaking, feature, fix)?
5. **Verdict:** ready, ready after N things, or not ready, with the list. Compare with your last report in memory and report only the difference; record today's state there.
