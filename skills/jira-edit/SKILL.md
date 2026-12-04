---
name: jira-edit
description: Change fields on an existing JIRA ticket - summary, description, priority, due date, labels, Unit, Account, parent/epic - or link two tickets (relates to, blocks, duplicates ...). Use when the user asks to rename, retitle, reprioritise, set or clear a due date, tag, label, move under an epic, change the unit or account, rewrite the description, or link tickets ("bump APP-142 to Critical", "due date Friday on WEB-57", "link OPS-31 to OPS-12", "APP-141 is blocked by APP-118"). Not for status (jira-status) or assignee (jira-assign). Always previews and waits for the user's OK. Also runs as /jira-edit <KEY> [what to change].
argument-hint: <TICKET-KEY> [what to change]
---

Edit a ticket through the bundled script. The script holds the login; you never handle
credentials (see "Credentials" in the jira-details skill).

## Steps

1. **Preview** (changes nothing). Pass only what is changing:
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-edit.ps1" -Key APP-142 -Priority Critical -DueDate 2026-12-15 -AddLabels "needs-client"
   ```
   | Option | Meaning |
   |---|---|
   | `-Summary "..."` | New title |
   | `-DescriptionFile path.md` | REPLACES the whole description (Markdown file). Fetch the ticket first and edit its text, rather than writing from scratch, unless the user wants it replaced. |
   | `-Priority Major` | Blocker, Critical, Major, Minor, Trivial, or `none` |
   | `-DueDate 2026-12-15` | or `none` to clear |
   | `-AddLabels a,b` / `-RemoveLabels c` | Labels (spaces become dashes) |
   | `-Unit "North Campus"` | Unit, or `none` |
   | `-Parent APP-120` | Move under a parent or epic |
   | `-Account ACME` | Billing account, by key or name |
   | `-LinkTo APP-118 -LinkType "is blocked by"` | Link, read as "<Key> <LinkType> <LinkTo>". Types: relates to, blocks / is blocked by, duplicates / is duplicated by, clones / is cloned by, causes / is caused by, implements / is implemented by |
2. **Show the user** each old -> new value (and the new description in full if replacing it).
   Ask: go ahead?
3. **Only after a clear yes**, run the identical command with `-Yes`.

## Rules

- Never replace a description the user hasn't seen the new version of.
- Credentials problems (`NOT SET UP`, 401): the user runs `setup-credentials.ps1` themselves.
