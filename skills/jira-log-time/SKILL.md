---
name: jira-log-time
description: Log time against a JIRA ticket in Tempo, as the user - hours, date and a short description, billed to the ticket's Account. Use when the user says to log, record, book or put time on a ticket ("log 1.5 hours on APP-142 for QA", "put 30 minutes on WEB-57 yesterday for the client call"). Shows what they already logged that day so double entries are caught. Always previews and waits for the user's OK. Needs a Tempo token. Also runs as /jira-log-time <KEY> <time> [description].
argument-hint: <TICKET-KEY> <time, e.g. 1h 30m> [what it was for]
---

Log a Tempo worklog through the bundled script. The script holds the login; you never handle
credentials (see "Credentials" in the jira-details skill).

## Steps

1. **Preview** (logs nothing):
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-log-time.ps1" -Key APP-142 -Time "1h 30m" -Date yesterday -Description "QA pass on the booking page"
   ```
   - `-Time`: `1h 30m`, `90m`, `1.5` (hours) or `1:30`.
   - `-Date`: `today` (default), `yesterday`, or `2026-12-03`.
   - `-Start 13:00` sets the start time (default 09:00); only matters for how the day looks in
     Tempo.
   - `-Description`: what the time was for, in the user's words. No double quotes inside it.
2. **Show the user** the ticket, date, time, account and description, plus any time already
   logged on that ticket that day. Ask: log it?
3. **Only after a clear yes**, run the identical command with `-Yes`.

## Rules

- Log only hours the user stated. Never estimate time for them.
- If the preview shows time already logged that day, point it out before they confirm.
- `No Tempo token` means Tempo was skipped at setup; the user can re-run `setup-credentials.ps1`
  and add one (see the README).
