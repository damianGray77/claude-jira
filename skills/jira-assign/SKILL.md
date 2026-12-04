---
name: jira-assign
description: Assign, reassign or unassign JIRA tickets - one or several at once. Use when the user says to assign, give, hand off, send back to, take, or unassign a ticket without changing its status ("assign APP-142 to Jordan", "give me WEB-57", "send OPS-31 back to Sam", "unassign APP-141"). If the status should change too, use jira-status with -Assignee instead. Always previews and waits for the user's OK. Also runs as /jira-assign <KEY...> <person>.
argument-hint: <TICKET-KEY> [more keys] <person | me | none>
---

Reassign tickets through the bundled script. The script holds the login; you never handle
credentials (see "Credentials" in the jira-details skill).

## Steps

1. **Preview** (sends nothing):
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-assign.ps1" -Keys APP-142,APP-143 -To "Jordan Lee"
   ```
   `-To` accepts a full or first name, `me`, or `none` (unassign). Several keys go comma-separated.
2. **Show the user** each ticket's current -> new assignee. Ask: go ahead?
3. **Only after a clear yes**, run the identical command with `-Yes`.

## Rules

- If the script says a name matches more than one person, ask the user which one; don't pick.
- If the ticket is also changing status, use the jira-status skill's `-Assignee` so it happens in
  one step.
- Credentials problems (`NOT SET UP`, 401): the user runs `setup-credentials.ps1` themselves.
