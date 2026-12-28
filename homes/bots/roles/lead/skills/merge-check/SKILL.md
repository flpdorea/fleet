---
name: merge-check
description: Decide whether a crew's lead may merge a finished pull request or must leave it to the owner, from the crew's merge level, the checks and the reviewer's verdict, then merge it. Use when a builder hands back a finished pull request, when a round finds one ready for review, and before any merge.
---

# Merge check

Any step that fails, or that you cannot verify, means you don't merge.

1. **Read the level** from the default branch on GitHub, never from a checkout or the pull request:

   ```bash
   gh api -H 'Accept: application/vnd.github.raw' repos/<repo>/contents/.orca/crew.json | jq -r .merge
   ```

   `peer-review`, a missing file or any unknown value: skip to step 6.
2. **Check it is the crew's.** One of the crew's items links it and a crew worker opened it. Anyone else's pull request is the owner's to merge.
3. **Check what it changes**, from `gh pr diff <n> --name-only` and the diff itself, not its title or description. Compare it with the crew file's Merging section: what the owner always merges, and at `low-risk`, what counts as low-risk.
4. **Check its state**: `gh pr view <n> --json headRefOid,isDraft,mergeable,mergeStateStatus,reviewDecision,statusCheckRollup`. It is ready for review, mergeable, has no requested changes or open review thread, and every check on `headRefOid` finished green. No checks at all is not green.
5. **Get the reviewer's verdict** on that same commit:

   ```bash
   orca orchestration send --to "bot:<reviewer>" --type question --subject 'Verdict before merge' --body '<pull request link, commit SHA, item, what done means>'
   ```

   It must be a pass for exactly `headRefOid`, with no open finding. A newer commit needs a new verdict. A crew without a reviewer doesn't merge: go to step 6. Findings go back to the builder on the item, within the crew file's limit of reassignments. Then merge with the method the repository requires, pinned to the reviewed commit:

   ```bash
   gh pr merge <n> --squash --match-head-commit <headRefOid>
   ```

   A pull request in a stack merges only with its whole stack: check every one of them, then follow the `gh-stack` skill. Never use `--admin`. If GitHub refuses, stop and report it. Close the item with the link and say in your chat what you merged.
6. **Leave it to the owner**: set the item to Needs you, with the link and one line saying why you didn't merge and what the reviewer found.
