# AI on demand

ADR 0001 removed Ask, templates, webhooks and the knowledge base, and PLAN.md listed them as out of scope. This
build brings back the parts people use a note taker for: asking about a Meeting or across Meetings, notes in a
chosen shape, follow-ups and briefs, and sending notes elsewhere. [GRANOLA_PARITY.md](../GRANOLA_PARITY.md) lists
each feature and the order they are built in.

## Why AI is back

- **Notes alone answer one question.** A summary says what the meeting was about. People also want to ask what
  someone committed to, find where pricing came up last month, or draft the follow-up, without reading transcripts.
- **The data is already here.** Every Meeting has a timestamped, speaker-labelled Transcript on disk. Until now only
  an outside app could use it, through `oats mcp`.
- **What ADR 0001 objected to still holds.** 1.x ran models and a knowledge base during the call. None of that
  returns.

## What stays true

1. **AI is never resident.** No model is loaded and no AI process runs while the app is idle or recording. Work
   happens only when the user asks, or at Processing after Stop.
2. **AI runs in an `oats` child, never in the app.** The app starts the child, passes API keys on stdin as it does
   for Processing, and the child exits when it has answered.
3. **It uses the Notes backend the user chose.** With the backend set to None, AI features are hidden or show one
   "Choose a Notes backend" row. Search, Folders and the recording notice need no backend.
4. **Only text leaves the Mac.** The Notes backend sees Transcript text and Notes. It never sees audio or screen
   snapshots unless the user turns that on for a backend they chose.
5. **The Transcript is the source of truth.** AI output lives in its own checkpoints and never rewrites the
   Transcript. An edited Meeting file is never overwritten.
6. **Nothing is sent without a click.** Email is drafted, never sent. A post to Slack, Notion or a webhook needs the
   user to press Send on a preview, or a rule they made themselves for a folder.

## Budgets

Unchanged from PLAN.md: idle memory under 60 MB, CPU while recording under 3% of one core. Asking during a Meeting
starts a child that reads the live transcript file, answers and exits, so it does not count against the recording
budget between questions.

## Limits

- Answers are only as good as the chosen backend. A small local model will miss things a large one finds.
- Asking across Meetings retrieves passages by keyword first. Embeddings are a later, optional step.
- Sharing links, accounts and a hosted MCP server stay out: they need a server, and BettrOats has none.
