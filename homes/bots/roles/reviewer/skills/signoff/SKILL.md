---
name: signoff
description: Run a project's own checks on a clean copy of a pushed commit and sign the commit off on GitHub when they pass. Use as part of a verdict before merging, when the crew plan names a sign-off script, and when the lead asks to sign a commit again.
---

# Sign-off

A sign-off is a GitHub status named `signoff` on one commit. It says this machine ran every check of the project on exactly that commit. The lead's merge script refuses a commit without it, so sign only what you reviewed and passed, and never by any other means.

1. **Run it**, once per commit, in the background with the longest timeout your shell tool allows, from your own folder. The checks may take 90 minutes, plus the wait for other runs:

   ```bash
   bash skills/signoff/run-signoff.sh <owner/repo> <full sha>
   ```

   It reads the script's name from `.orca/crew.json` on the default branch, clones the repository, runs the script on that commit and posts the result. Runs wait for each other. In a stack, sign every layer, bottom to top.
2. **Act on its last line:**
   - `SIGNED`: the commit is signed.
   - `FAILED`: a finding like any other. Read the log it names and answer with the failing check, its shortest decisive line and the likely file:line. If it looks unrelated to the change, use the `ci-triage` skill, and run it again once at most. Never sign a commit whose checks you had to skip.
   - `UPDATE`: the branch lacks the latest default branch. Say so in the verdict; the builder updates it and the new commit needs a new review and sign-off.
   - `NONE`: the project relies on its GitHub checks. Nothing to do.
   - `ERROR`: nothing was signed. Fix what is yours (disk space goes to the operator or the owner) and run it again once; otherwise say so in the verdict. A run that was stopped before its last line signed nothing either.
3. **Keep the machine clean.** If the line says it could not remove a folder, or `docker ps` shows containers the run started, tell the owner. Never remove containers or volumes you can't tie to the run.
