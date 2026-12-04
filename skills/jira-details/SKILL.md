---
name: jira-details
description: Fetch JIRA ticket details - description, comments, worklogs, attachments and child tickets - via a bundled script. Use whenever a JIRA ticket key like APP-142, WEB-50 or OPS-31 comes up and the details are needed ("what's on APP-142", "pull up that ticket", "what did Jordan say on it", "what's the estimate", "how much time is logged"), and before commenting on, moving or editing a ticket you have not read yet. Also runs as /jira-details <TICKET-KEY> [more keys] [--deep] [--full]. Read-only. Its sibling skills write to Jira - jira-create, jira-comment, jira-status, jira-assign, jira-edit, jira-log-time - and jira-search finds tickets.
argument-hint: <TICKET-KEY> [TICKET-KEY-2] ... [--deep] [--full] [--download]
---

Fetch the ticket(s) named in `$ARGUMENTS` by running the bundled script, then answer from what it
returns.

```
powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-details.ps1" -Keys APP-142,APP-118
```

## Arguments

- **Ticket keys**: any token like `ABC-123`, comma-separated to `-Keys`. Case doesn't matter.
- **`--deep`** -> `-Deep`: also expand each direct child ticket (one level).
- **`--full`** -> `-Full`: unabridged worklog and child tables (summarised by default:
  worklogs grouped by person, children as status counts plus the open ones).
- **`--download`** -> `-Download`: save attachments to `%TEMP%\jira-attachments\<KEY>\`. Pair it
  with `-DownloadFilter *.pdf` (a wildcard) unless every file is wanted. Then read the files from
  there with the ordinary tools.

## The output is for you

The script's output lands in your context, not on the user's screen. Don't retype it: copying a
busy ticket back out costs a minute of generation and the user can open the ticket in Jira.
Instead:

- Answer the actual question first, in a sentence or two ("Estimate is 11.5 hours; Jordan posted
  it on Aug 18").
- When the user asks for a summary, give one: what the ticket is, where it stands, who has it,
  what's blocking it, the latest meaningful comment.
- Call out what matters: a comment that changes the plan, an attachment holding the real spec, a
  child ticket covering the same ground, time logged versus the estimate.
- When nothing stands out, say so briefly.

## Credentials

Every jira-* script reads the login from `credentials.psd1` beside the scripts, in
`{{SCRIPTS}}`. That file holds the user's personal Jira API token and Tempo token.

- **Never open, read, print, copy or edit `credentials.psd1`**, and never ask the user to paste a
  token into the chat. Anything in this conversation is stored in the transcript. The scripts
  load the file themselves; that is the whole point of going through them.
- To check the setup, run the connection test. It prints who you're signed in as and never a
  token:
  ```
  powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-check.ps1"
  ```
- If a script says `NOT SET UP`, or a token was rejected (401), the user fixes it **themselves**:
  open a PowerShell window (not through Claude) and run
  ```
  powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\setup-credentials.ps1"
  ```
  It prompts for the tokens with hidden input. Point them to the README in the claude-jira repo
  for how to get the tokens.

## Failure modes worth knowing

- A ticket that can't be fetched (wrong key, no permission) shows as `_Could not fetch: ..._`
  and the rest still come back; check for that line.
- Only the first 100 children are listed; the script says so when there are more.
- Worklogs come from Tempo (with names and descriptions). If there is no Tempo token, the script
  falls back to Jira's worklogs, which list at most 20 and carry no person, and says the total
  may be short. Pass that caveat on when quoting hours.
