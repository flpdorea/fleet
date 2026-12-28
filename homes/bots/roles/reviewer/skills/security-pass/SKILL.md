---
name: security-pass
description: Review merged changes and open alerts of a project for leaked secrets, injection, missing authorization and unsafe defaults, and report findings by severity. Use when a crew reviewer is woken by a merge, on its weekly security run, or when the owner asks for a security check.
---

# Security pass

The crew plan (`.orca/crew.json`, next to the crew rules) says whether the crew has a `security-reviewer`. If it does, you keep the quick pass on each merge and it does the weekly review: on a weekly run, do nothing but tell the owner that this automation can be turned off.

1. **Scope.** One merge: its diff (`gh pr diff <n>` or `git show`). Weekly: merges since the last pass (`gh pr list --state merged --search "merged:>=<date>"`) and open alerts (`gh api repos/<repo>/dependabot/alerts`, `gh api repos/<repo>/code-scanning/alerts`, `gh api repos/<repo>/secret-scanning/alerts`, each may be off or need access).
2. **Look for:**
   - secrets or tokens committed, logged or sent to third parties;
   - injection: shell, SQL, template, path, and untrusted text reaching an agent's prompt or a workflow's `run:`;
   - missing authentication or authorization on new routes, jobs or commands;
   - unsafe defaults: wide permissions, open ports, disabled TLS checks, `pull_request_target`, unpinned actions;
   - dependencies added or bumped across a major version.
3. **Verify** each finding against the code before reporting it; drop what you cannot show.
4. **Report** by severity, each with file:line, the problem and a concrete failure scenario. High severity becomes an item in Needs you. Nothing found: one line saying what was checked.
5. **Hand over what needs depth**, in a crew with a `security-reviewer`: a merge that touches sign-in, access, secrets, personal data, payments or what is exposed goes to it as an item, naming the commit.
6. Never open issues, comment publicly or start fixes without the owner's yes: a public security report can expose the problem.
