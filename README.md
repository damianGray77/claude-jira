# claude-jira

Skills that let Claude Code read and work on your Jira Cloud site for you: look up tickets, search,
create tickets, comment, move tickets through the workflow, reassign, edit fields and log Tempo
time. Everything Claude writes goes out **under your own name**.

| Skill | What you'd say | Changes Jira? |
|---|---|---|
| `jira-details` | "What's on APP-142?" · "What did Jordan say on WEB-57?" · "How much time is logged on OPS-31?" | No |
| `jira-search` | "What's waiting on me in QA?" · "What's Ready For Production?" · "Anything overdue?" · "What did Jordan move this week?" | No |
| `jira-create` | "Make a bug in APP for the booking page problem, assign it to Jordan" · "Add a sub-task under APP-120 for the export" | Yes |
| `jira-comment` | "Comment on APP-142 that QA passed on staging and tag Jordan" | Yes |
| `jira-status` | "Move WEB-57 to Ready For Production and give it to Jordan" · "Close OPS-31 as fixed" | Yes |
| `jira-assign` | "Assign APP-141 and APP-142 to me" · "Send OPS-31 back to Sam" | Yes |
| `jira-edit` | "Bump APP-142 to Critical, due Friday" · "Link APP-141 to APP-118" · "Set the Unit on APP-150 to North Campus" | Yes |
| `jira-log-time` | "Log 1.5 hours on APP-142 for QA" · "Put 30 minutes on WEB-57 yesterday for the client call" | Yes (Tempo) |

You don't need to type the skill names. Ask in plain English and Claude picks the right one. You
can also type them as commands, e.g. `/jira-details APP-142` or `/jira-search what's in QA`.

## How it stays safe

- **Claude never sees your tokens.** They live in a file on your computer that only the scripts
  read. You type them into a setup script yourself, with hidden input. Never paste a token into a
  Claude chat: everything in a chat is saved in its history.
- **Nothing is sent without your OK.** Every skill that changes Jira shows you a preview first:
  the ticket, the change, the exact comment or description, who gets notified. It only goes
  through after you say yes. If the preview isn't right, tell Claude what to change.
- **It's you in Jira.** Comments, new tickets, status changes and time all appear under your
  name, with exactly the permissions your Jira account already has.

---

## Setup (about 10 minutes, once)

### 1. What you need

- **Claude Code**, either the **Code** tab in the Claude desktop app or `claude` in a terminal.
  These skills run scripts on your computer, so they don't work in the ordinary Claude chat.
- **Windows** with PowerShell (built in).
- Access to this GitHub repository (ask whoever shared it with you if the link gives you a 404).

### 2. Download the skills

**With Git** (easiest for updates). Open PowerShell and run:

```powershell
cd $HOME\Documents
git clone <the repository URL you were given>
```

**Without Git:** on the GitHub page click **Code -> Download ZIP**, and extract it to
`Documents\claude-jira`.

### 3. Run the installer

In PowerShell:

```powershell
cd $HOME\Documents\claude-jira
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

This copies the skills into `%USERPROFILE%\.claude\skills`. It also adds a rule to Claude's
settings so Claude's file tools can't open your credentials file. Your old settings are backed
up first.

### 4. Get your Jira API token

1. Go to **https://id.atlassian.com/manage-profile/security/api-tokens** and sign in with your
   work Atlassian account.
2. Click **Create API token**. Use the plain one, **not** "Create API token with scopes".
3. Name it something like `Claude` and pick an expiry date (the longest allowed is a year).
   Put a reminder in your calendar a few days before it expires.
4. Click **Create**, then **Copy**. Keep the window open until step 6. Atlassian shows the token
   only once.

### 5. Get your Tempo API token

This one is optional, but without it worklogs show without names and **Log time** won't work.

1. Open Jira, then open **Tempo** (from the **Apps** menu at the top).
2. In Tempo, click **Settings** (the gear in Tempo's left sidebar).
3. Under **Data Access**, choose **API Integration**.
4. Click **+ New Token**. Name it `Claude`, set an expiry, and choose **Full access**.
5. Click **Confirm**, then copy the token.

### 6. Save the tokens

In PowerShell (yourself, not through Claude):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.claude\skills\jira-details\scripts\setup-credentials.ps1"
```

It asks for your Jira address (the `https://<something>.atlassian.net` you open Jira at), your
Atlassian login email, then the Jira token, then the Tempo token. Paste with
**right-click** (nothing shows as you paste; that's normal) and press Enter. Press Enter on its
own to skip Tempo. It then checks the connection and should print:

```
Jira  : OK -- signed in as <your name> (<your email>) at https://yourcompany.atlassian.net
Tempo : OK
```

### 7. Try it

Start a **new** Claude Code session (skills load when a session starts) and ask:

> What's waiting on me in QA?

Then something that writes, to see the preview step:

> Comment on APP-142 that I'm looking at this today.

Claude shows you the comment and asks before posting. Say no if you don't want it posted.

---

## Day to day

- **Be specific about people and tickets.** "Assign it to Jordan" works. If two people match a
  name, Claude asks which one you meant.
- **Account and Unit.** Every ticket needs an Account (who the work bills to). Claude fills
  it in from the parent ticket or the project's usual account, and the preview shows which. For
  work tied to one client unit or site (North Campus, Downtown ...), tell Claude the unit and it sets
  the **Unit** field.
- **Statuses.** Which moves are possible depends on where a ticket is now. Ask "what can APP-142
  move to?" to see the options.
- **Tickets can't be deleted** through these skills (or the API). A ticket made by mistake gets
  closed with resolution "Won't Do".
- **Time** is only logged when you say how much. Claude never estimates hours for you, and the
  preview warns you if you've already logged time on that ticket that day.

## When something goes wrong

| Message | What to do |
|---|---|
| `NOT SET UP` | Do step 6. |
| `(401) ... was rejected` | Your token expired or was revoked. Make a new one (step 4 or 5) and re-run step 6. |
| `(403) ... does not have permission` | Your Jira account can't do that on this project. Ask a Jira admin. |
| `cannot move to '...'. Available: ...` | That status isn't reachable from where the ticket is now. Pick one from the list, or step through the statuses in between. |
| `matches more than one person` | Tell Claude the full name. |
| `needs field '...', which this script does not fill` | Make that particular move in Jira itself. |
| Claude doesn't seem to know the skills | Start a new session. If it still doesn't, re-run step 3. |
| PowerShell says scripts are disabled | Always run scripts with the `powershell -NoProfile -ExecutionPolicy Bypass -File ...` form shown above. |

Check the connection any time (safe to run through Claude too, it never prints a token):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.claude\skills\jira-details\scripts\jira-check.ps1"
```

## Updating

```powershell
cd $HOME\Documents\claude-jira
git pull
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

(With the ZIP: download it again, extract over the old folder, and run the installer.) Your
tokens are kept.

## Removing

Delete these folders from `%USERPROFILE%\.claude\skills`: `jira-details`, `jira-search`, `jira-create`,
`jira-comment`, `jira-status`, `jira-assign`, `jira-edit`, `jira-log-time`. Deleting `jira-details`
also deletes your saved tokens. Revoke the tokens too: on the Atlassian page from step 4 and in Tempo's
API Integration page.

---

## For maintainers

- `skills/<name>/SKILL.md` tells Claude when to use a skill and how. `{{SCRIPTS}}` is replaced
  with the installed scripts folder by `install.ps1`.
- All scripts live in `skills/jira-details/scripts`, next to `credentials.psd1`. `JiraCommon.psm1` holds
  the shared pieces: loading credentials, HTTP, resolving people, accounts, Markdown -> Jira wiki
  markup, and the preview format.
- Every write script previews by default and sends only with `-Yes`. Keep it that way.
- Keep `.ps1`/`.psm1` files ASCII-only. Windows PowerShell 5.1 misreads non-ASCII characters in a
  file without a BOM.
- `install.ps1 -CredentialsFrom <path>` uses a credentials.psd1 that already lives elsewhere (another
  tool's copy) through a one-line `credentials.path` pointer, so the tokens exist only once.
- `$env:CLAUDE_JIRA_CREDENTIALS` points the scripts at a credentials file elsewhere, for testing
  from a checkout.
- Jira specifics baked in: Account is `customfield_10700` (a Tempo field, required on every
  project), Unit is `customfield_11719`, and Closed/Deployed moves require Resolution +
  Account.
