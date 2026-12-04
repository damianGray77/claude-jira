---
name: jira-search
description: Search JIRA and list matching tickets - a person's queue, everything in a status, what changed recently, overdue work, a project's open bugs, an epic's children. Use for questions like "what's waiting on me", "what's in QA for WEB", "what did Jordan move this week", "anything overdue?", "open bugs", "what's Ready For Production", or before a standup or status report. Read-only. Also runs as /jira-search [question or JQL].
argument-hint: [question in plain English, or JQL]
---

Turn the user's question into JQL and run it through the bundled script, which prints a compact
table (key, type, status, assignee, priority, updated, due, summary). Read-only: nothing is
changed, so no confirmation is needed.

```
powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-search.ps1" -Jql "assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC"
```

`-Max 100` raises the row limit (default 50). For a long query, write it to a file and pass
`-JqlFile`.

## Writing the JQL

- Use **single quotes** for values: `status = 'Ready For QA'`. Double quotes inside the query are
  stripped on the way into PowerShell.
- **People**: `currentUser()` is the user. For anyone else write `@[Full Name]`; the script swaps
  in their account id. `assignee = @[Jordan Lee]`
- **Statuses** used here: Open, Design, Ready To Assign, Approved For Dev, Development,
  Ready For QA, QA, Ready For Production, Deployed, Closed. `statusCategory != Done` means
  "still open".

| Question | JQL |
|---|---|
| My open work | `assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC` |
| Waiting on me to QA | `assignee = currentUser() AND status in ('Ready For QA', 'QA') ORDER BY updated` |
| Ready to deploy | `status = 'Ready For Production' ORDER BY project, updated` |
| One project's open bugs | `project = APP AND issuetype in (Bug, 'Bug Sub-task') AND statusCategory != Done` |
| What someone moved this week | `status CHANGED BY @[Jordan Lee] AFTER -7d ORDER BY updated DESC` |
| Moved into QA this week | `status CHANGED TO 'Ready For QA' AFTER -7d` |
| Overdue | `duedate < now() AND statusCategory != Done ORDER BY duedate` |
| Due this week | `duedate >= startOfWeek() AND duedate <= endOfWeek()` |
| Created recently | `project = WEB AND created >= -14d ORDER BY created DESC` |
| Epic / parent's children | `parent = WEB-60` |
| A unit's tickets | `cf[11719] ~ 'North Campus'` (Unit) |
| Text search | `text ~ 'booking' AND project = APP` |
| Unassigned and open | `assignee is EMPTY AND statusCategory != Done` |

## Presenting

The table lands in your context; the user does not see tool output. Answer the question rather
than reprinting the table: counts, what needs their attention, anything stale, overdue or
blocked, grouped the way they'd act on it. Reproduce rows only when they asked for a list, and
then just the ones that matter. Say when results were capped ("showing 50 of about 120").
