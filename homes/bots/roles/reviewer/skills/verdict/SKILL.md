---
name: verdict
description: Review finished pull requests at an exact commit and answer the crew's lead with a verdict it can merge on. Use when the lead asks for a verdict before merging.
---

# Verdict

1. **Pin the commit.** The lead's question names each pull request and its full SHA. If `gh pr view <n> --json headRefOid` shows another, say so and stop.
2. **Read the rules**: the Merging section of the crew file, from the default branch (`gh api -H 'Accept: application/vnd.github.raw' repos/<repo>/contents/.orca/crew.md`).
3. **Review the diff** against what the item says done means: bugs, missing tests, risky changes. Look for anything that makes checks prove less: tests removed, skipped or loosened, or a weakened check script or setting. Then check the evidence with the `proof-check` skill: a criterion nobody showed is a finding.
4. **For a fix that may be low-risk**, see its new test fail without the fix and pass with it, in a scratch worktree that you remove afterwards. Not run: not low-risk.
5. **Answer** with `orca orchestration reply`, for each pull request: its full SHA; pass or fail; every open finding with file:line; `low-risk` or `not low-risk` with the reason; and `owner` if the Merging section leaves it to the owner. In a stack, judge every layer.
