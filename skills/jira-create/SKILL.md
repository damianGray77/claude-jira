---
name: jira-create
description: Create a JIRA ticket - bug, task, improvement, deployment, epic, story or a sub-task under an existing ticket - with description, assignee, priority, due date, labels, Account and Unit. Use when the user asks to create, open, file, log, raise or write up a ticket ("make a bug for the booking page issue", "create a deployment ticket for Wednesday", "add a sub-task under APP-120 for the export"). Drafts the ticket, previews it, and only creates it after the user's OK. Also runs as /jira-create [project] [what it is].
argument-hint: [PROJECT or PARENT-KEY] [what the ticket is for]
---

Create a ticket through the bundled script. The script holds the login; you never handle
credentials (see "Credentials" in the jira-details skill).

## Steps

1. **Pin down the essentials** from what the user said, asking only for what is missing:
   - **Project** key (APP, WEB, OPS ...) or a **parent** ticket (for a sub-task, or a
     ticket inside an Epic). With `-Parent` the project comes from the parent.
   - **Type**: Bug, Task, Improvement, New Feature, Deployment, Epic, Story, or for sub-tasks
     Bug Sub-task / Improvement Sub-task / New Feature Sub-task / Sub-task. List a project's types
     with `-ListTypes -Project APP` when unsure.
   - **Summary**: a short title in the team's style (look at a sibling ticket if unsure).
   - Optional: assignee, priority (Blocker, Critical, Major, Minor, Trivial; the team mostly uses
     Major), due date, labels, and **Unit** for work tied to one particular client unit or site
     (e.g. North Campus, Downtown). Ask about the Unit if the work is clearly for one client unit or site
     and the user didn't say.
2. **Write the description** in Markdown to a `.md` file (scratchpad or `%TEMP%`): what is wrong
   or wanted, steps to reproduce or acceptance notes, and anything the developer needs. Use
   `@[Full Name]` to mention someone.
3. **Preview** (creates nothing):
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-create.ps1" -Project APP -Type Bug -Summary "Booking page shows 0 hours for expired timeslots" -DescriptionFile "C:\path\to\desc.md" -Assignee "Jordan Lee" -Priority Major -Unit "North Campus"
   ```
   Other options: `-Parent APP-120`, `-DueDate 2026-12-20`, `-Labels "client-request,qa"`,
   `-Account <key or name>`.
4. **Show the user** the preview: project, type, parent, summary, Account, assignee and the
   description. Ask: create it?
5. **Only after a clear yes**, run the identical command with `-Yes`, then give the user the new
   key and link.

## Account

Every project requires the Account (billing) field. The script fills it automatically from the
parent ticket, or from the account the project's recent tickets use, and the preview says which.
Only pass `-Account` when the user says this work bills somewhere unusual.

## Rules

- Default to fewer tickets. If a request could be one ticket or several, propose the split and
  let the user choose before creating anything.
- Never create without an explicit yes for that ticket. Tickets cannot be deleted through the
  API, only closed, so a mistaken ticket leaves a trace.
- Don't put double quotes inside `-Summary`; use single quotes or rephrase.
- Credentials problems (`NOT SET UP`, 401): the user runs `setup-credentials.ps1` themselves.
