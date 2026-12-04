---
name: jira-comment
description: Add a comment to a JIRA ticket - status notes, QA results, questions for a developer, client-call outcomes - with @mentions that notify people. Use when the user asks to comment on, note on, reply on, update or tell someone something on a ticket ("comment on APP-142 that QA passed", "ask Jordan on WEB-57 whether...", "post the call notes to OPS-31"). Always previews and waits for the user's OK before posting. Also runs as /jira-comment <KEY> [what to say].
argument-hint: <TICKET-KEY> [what to say]
---

Post a comment on a JIRA ticket through the bundled script. The script holds the login; you never
handle credentials (see "Credentials" in the jira-details skill).

## Steps

1. **Know the ticket.** If you have not read it this session and the comment depends on it, fetch
   it first with the `jira-details` skill.
2. **Draft the comment** in plain Markdown, in the user's voice. Keep it the length the user would
   write by hand. To notify someone, write `@[Full Name]` (square brackets, e.g.
   `@[Jordan Lee]`); the script turns that into a real Jira mention.
3. **Write the draft to a file** with the Write tool: a `.md` file in your scratchpad or
   `%TEMP%`. Never pass the comment on the command line.
4. **Preview** (sends nothing):
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -File "{{SCRIPTS}}\jira-comment.ps1" -Key APP-142 -BodyFile "C:\path\to\comment.md"
   ```
5. **Show the user** the ticket, who will be notified, and the comment text. Ask: post it?
6. **Only after a clear yes**, run the identical command with `-Yes` added. If they ask for
   changes, edit the file and preview again.
7. Report the link the script prints.

## Formatting

Markdown is converted to Jira's format: `**bold**`, `*italic*`, `` `code` ``, bullets and numbered
lists (indent two spaces to nest), `[text](url)`, `> quote`, tables, and fenced code blocks.

## Rules

- Never post without an explicit yes for that comment. A yes for one comment is not a yes for
  the next.
- `@[Name]` must match exactly one Jira user; if the script says a name is ambiguous, ask the user
  which person they meant.
- If the script prints `NOT SET UP` or a 401, the user must run `setup-credentials.ps1`
  themselves (see the jira-details skill). Never ask them to paste a token into the chat.
