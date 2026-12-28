---
name: merge-check
description: Decide whether a crew's lead may merge the pull requests a builder handed back or must leave them to the owner, from the crew's merge level, the reviewer's verdict and a script that checks GitHub, then merge them. Use when a builder hands an item back with finished pull requests, when the reviewer answers with a verdict, and before any merge.
---

# Merge check

You merge only what a builder of your crew handed back to you on an item you now hold. Any other pull request is the owner's, whoever its author seems to be: bots and the owner share one GitHub account. Any step that fails, or that you cannot verify, means you don't merge.

`<repo>` is the crew's repository, `owner/name`.

1. **Read the rules** from the default branch on GitHub, not the checkout, which may be on another branch:

   ```bash
   gh api -H 'Accept: application/vnd.github.raw' repos/<repo>/contents/.orca/crew.md
   gh api -H 'Accept: application/vnd.github.raw' repos/<repo>/contents/.orca/crew.json | jq -r .merge
   ```

   At `peer-review`, or with a file or level missing: step 5.
2. **Judge the change** from `gh pr diff <n> --repo <repo>`, not its title or description, against the Merging section. If it is the owner's to merge: step 5.
3. **Ask the reviewer**, once per commit, then end your turn; the answer wakes you:

   ```bash
   orca orchestration send --to "bot:<reviewer>" --type question --subject 'Verdict before merge' --body '<pull request links with their full commit SHAs, the item, what done means>'
   ```

   Comment on the item that you asked, and when. No reviewer in the crew, or no answer by the first work round at least two hours later (a day later when the crew plan names a `signoff` script, whose checks take time): step 5. Ignore a verdict on an item you no longer hold.

   - **Findings:** keep the item and ask the builder, with `--type question`, to fix them and reply with every pull request's new SHA (a fix low in a stack changes the ones above). Then ask for a new verdict. After a second verdict with findings: step 5.
   - **A pass** for the exact commits, where neither you nor the reviewer called it the owner's: step 4.
   - **Anything else**, such as `owner` or a fail with no findings: step 5. If the reviewer found another commit than you named, ask once more with the current one; a second time, step 5.
4. **Merge** with the script next to this file, in the turn the pass arrives:

   ```bash
   bash skills/merge-check/merge-gate.sh --merge [--low-risk] <repo> <pr>:<sha> [<pr>:<sha>...]
   ```

   It re-reads the level, checks, sign-off, threads, files and commits, then merges. List a stack whole, bottom to top. Pass `--low-risk` only when the reviewer's verdict says low-risk for every pull request listed. Never merge any other way.

   - `MERGED`: close the item with the links and say in your chat what you merged.
   - `WAIT`: in the same turn, wait with `gh pr checks <n> --repo <repo> --watch` (at least three minutes when it was just marked ready) and run it again, three times at most. Still `WAIT`: step 5.
   - `UPDATE`: ask the builder, with `--type question`, to update the branch and reply with the new SHAs, then ask for a new verdict. Once per item: a second time, step 5.
   - `UNVERIFIED`: the merge was started. Set the item to Needs you at once, saying that it may have merged something nobody reviewed, with the script's line. Don't merge anything else until the owner answers.
   - `OWNER`: step 5. If all it says is that the reviewer has not signed a commit it passed, ask the reviewer once to sign it, then run it again.
5. **Leave it to the owner**: set the item to Needs you, with the links, why you didn't merge and what the reviewer said, then reassign it to the owner (`--to owner`). You no longer hold it, so don't check it again.
