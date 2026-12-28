---
name: verdict
description: Review finished pull requests at an exact commit and answer the crew's lead with a verdict it can merge on. Use when the lead asks for a verdict before merging.
---

# Verdict

1. **Pin the commit.** The lead's question names each pull request and its full SHA. If `gh pr view <n> --json headRefOid` shows another, say so and stop.
2. **Read the rules**: the Merging section of the crew file, from the default branch (`gh api -H 'Accept: application/vnd.github.raw' repos/<repo>/contents/.orca/crew.md`).
3. **Review the diff** against what the item says done means: bugs, missing tests, risky changes. Look for anything that makes checks prove less: tests removed, skipped or loosened, or a weakened check script or setting.
4. **For a fix that may be low-risk**, see its new test fail without the fix and pass with it, in a scratch worktree that you remove afterwards. Not run: not low-risk.
5. **Sign it off**, only if it passed and the crew plan names a sign-off script (`signoff` in `.orca/crew.json`, read from the default branch as in step 2): follow the `signoff` skill. Its failure makes the verdict a fail.
6. **Answer** with `orca orchestration reply`, for each pull request: its full SHA; pass or fail; signed, not signed and why, or no sign-off in this project; every open finding with file:line; `low-risk` or `not low-risk` with the reason; and `owner` if the Merging section leaves it to the owner. In a stack, judge every layer.
