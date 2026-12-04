---
name: jira-status
description: Move a JIRA ticket through its workflow - to Ready For QA, QA, Ready For Production, Deployed, Closed, Approved For Dev and so on - optionally reassigning it and adding a comment in the same step. Use when the user says to move, send, push, pass, fail, close, reopen or mark a ticket ("move APP-142 to Ready For Production", "QA passed on WEB-57, send it to Jordan for deploy", "close OPS-31 as fixed", "what can APP-142 move to?"). Always previews and waits for the user's OK. Also runs as /jira-status <KEY> [status].
argument-hint: <TICKET-KEY> [target status]
---

Change a ticket's status through the bundled script. The script holds the login; you never handle
credentials (see "Credentials" in the jira-details skill).

## Steps

1. **See what is possible.** Which moves exist depends on the ticket's current status and type.
   When the target is not obviously available, list them:
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-status.ps1" -Key APP-142 -List
   ```
2. **Preview the move** (sends nothing):
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-status.ps1" -Key APP-142 -To "Ready For Production" -Assignee "Jordan Lee" -CommentFile "C:\path\to\note.md"
   ```
   - `-To` takes the status name (or the move's name), case-insensitive.
   - `-Assignee` (optional) hands the ticket on in the same step: a name, `me`, or `none`.
     Moving a ticket on usually means handing it to whoever acts next, so ask the user who
     that is if they did not say and it isn't obvious.
   - `-CommentFile` (optional) adds a comment with the move. Write it to a `.md` file first; same
     Markdown and `@[Full Name]` rules as the jira-comment skill.
   - `-Resolution` applies only to moves that ask for one (Closed, Deployed). It defaults to
     `Done`; others include Fixed, Won't Fix, Duplicate, Incomplete, Cannot Reproduce,
     QA Complete, Won't Do. The script lists the allowed values if one is wrong.
3. **Show the user** the before -> after status, assignee change, resolution and any comment. Ask:
   go ahead?
4. **Only after a clear yes**, run the identical command with `-Yes`. Report the final status
   the script prints.

## Rules

- One explicit yes per move. "Close these five" means previewing all five and getting one yes for
  that list, not closing anything else later.
- The Account field that Closed/Deployed screens require is carried over from the ticket
  automatically; mention it only if the script says it had to guess.
- If the script says the move needs a field it cannot fill, tell the user to make that move in
  Jira directly.
- Credentials problems (`NOT SET UP`, 401): the user runs `setup-credentials.ps1` themselves.
  Never ask for a token in chat.
