# Granola parity for BettrOats

This spec covers everything Granola does that BettrOats should do too, AI included. For each feature it gives what BettrOats already has, what is missing, how to build the missing part inside the current architecture, and a build order of small pieces that can each ship on their own. It is written for an agent starting fresh, with no other context; [§6](#6-context-for-a-fresh-agent) explains how to work in this repo.

The code was surveyed on branch `live-transcript` at `990d2dc` (13 December 2026). Granola's public pages were read the same day.

---

## 0. Sources

| Key | Page | What it covers |
|---|---|---|
| [H] | https://www.granola.ai/ | Overview: bot-free capture, notes ready at the end of the call, platforms, FAQ |
| [N] | https://www.granola.ai/ai-note-taker | The AI note taker: rough notes plus transcript, editing, search, free-plan limits |
| [C] | https://www.granola.ai/chat | Chat: during a meeting, in a folder, across all meetings; recipes; writing from conversations |
| [M] | https://www.granola.ai/mcp | The MCP server pitch: search, citations, write tools |
| [D] | https://docs.granola.ai/help-center/sharing/integrations/mcp | MCP setup per client, the full tool list, plan limits, rate limits |
| [P] | https://www.granola.ai/pricing | What each plan includes: Basic, Business, Enterprise |
| [I] | https://www.granola.ai/integrations | Native and Zapier integrations |
| [S] | https://www.granola.ai/security | Data handling, audio, retention, providers |
| [V] | https://www.granola.ai/voice-typing | Voice typing (dictation into any app) |
| [E] | https://www.granola.ai/enterprise | Enterprise and admin features, pre-meeting briefs |

Not read: `/ai-meeting-assistant`, `/use-cases/*`, the docs.granola.ai help center beyond the MCP page, and the API docs. Read them if a section below needs more detail.

**What the user cares about most** (paraphrased from [H] and [C]):
1. **Understanding, not just transcribing.** Notes should capture what people meant: intent, tone, what was stressed. A transcript squeezed into a summary is not enough.
2. **Ask away.** Ask questions during a meeting, across a folder of calls, or across the whole history, and get answers in seconds.
3. **Keep the momentum.** Draft a follow-up email, a next-steps summary for Slack, or a brief, grounded in what was actually said.

---

## 1. Principles for porting Granola to BettrOats

BettrOats is a **local-first Mac app**. Granola is a cloud service with accounts. Port the user-facing behaviour, not the cloud design.

1. **Granola's hosted model maps to "the Notes backend the user chose".** That is `NotesConfig`: OpenAI-compatible, Anthropic, Gemini, or a local model through Ollama, LM Studio, MLX or llama.cpp presets (`OatsCore/Backends.swift`, `Presets.swift`).
   - Every AI feature here uses that backend through `NotesBackend.complete(system:user:)`, or a streaming variant added next to it.
   - With the backend set to `none`, AI features are hidden or show a single "Choose a Notes backend" row. Nothing breaks.
2. **AI runs in the `oats` child process, never in the app process.** The app already starts `oats process|live|draft|…` through `AppModel.oatsChild` and passes API keys as JSON on stdin (`PassedSecrets`, `OATS_APP_CHILD=1`). Keep it that way: the app target never links OatsOnDevice, and keys never go to disk or the command line.
3. **Text only leaves the Mac.** The Notes backend sees transcript text and notes. It never sees audio or screen snapshots. If a feature wants images (asking about slides), it is opt-in, says so, and goes only to a backend the user chose.
4. **Transcripts are the source of truth and are never rewritten by AI.** AI output lives in its own checkpoints (`notes.json`, new `chat/*.json`, …). An edited Meeting file is never overwritten (`Processing.editMeetingFile` / the `-2` sibling rule).
5. **Nothing is sent anywhere without the user pressing a button.** Email is drafted, never sent. Slack, Notion and webhooks post only on an explicit click, or through a folder auto-post rule the user created themselves.
6. **This is a deliberate reversal of [ADR 0001](adr/0001-v2-is-a-post-call-recorder.md).** ADR 0001 and PLAN.md "Out of scope for 2.0" removed Ask, templates and webhooks. **Start by writing ADR 0008, "AI on demand"** (step A0 below). It should record:
   - why AI is back;
   - that AI is still never resident: no model loaded while idle or recording, and work happens only when the user asks or at Processing;
   - the budgets it keeps: idle under 60 MB, recording CPU under 3%.
7. **App source budget.** PLAN.md says the app's source stays under 6k lines; it is about 9.6k now. Put new UI in new files and keep edits to `AppModel.swift`, `MeetingsWindow.swift` and `SettingsView.swift` to a few lines each, which also keeps merges clean. Put logic in OatsCore so it can be unit-tested.

---

## 2. Feature matrix

Status: ✅ has it · 🟡 partly · ❌ missing · ⛔ out of scope (see [§5](#5-out-of-scope-and-why)).

### 2.1 Capture and recording

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Captures device audio, so no bot joins the call | [H], [S] | `LiveCapture`: mic through AVAudioEngine plus system audio through a Core Audio process tap (OatsCapture) | ✅ |
| Works with any meeting app; in-person meetings too | [H], [I] | `CallApp.known` covers Zoom, Teams, Meet in browsers, FaceTime, Webex, Slack, Discord and more. In-person meetings are handled by **Self-recording**, the mic alone (`AppModel.startSelfRecording`, ⌃⌥⌘M) | ✅ |
| Detects upcoming meetings from the calendar and reminds you | [I], [H] | EventKit: the Up next sidebar (`UpNext.swift`) and the next meeting in the menu panel. `CallStartPrompt` appears 1 minute before an event with a call link | ✅ |
| Never starts by itself | [S] | Only after you click: call detection asks, and a calendar event asks | ✅ |
| Lets other people know you're transcribing (chat message, watermark) | [H], [S], [P] | Nothing | ❌ → [F16](#f16-let-people-know) |
| Audio is not stored, only transcript and notes | [S], [P] | Audio is kept as `.m4a` for playback and re-processing. "Delete audio after transcribing" is a setting | 🟡 by design (playback is a BettrOats feature) |
| Mobile capture (iPhone, Android), Apple Watch | [H], [P], [E] | None | ⛔ |
| Windows | [H] | None | ⛔ |

### 2.2 Transcription

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Transcribes live during the meeting | [N], [S] | Live preview through the `oats live` child, shown as subtitles, notch or window (ADR 0007). The Meeting file comes from whole-track transcription after Stop, and `oats draft` makes it ready seconds after Stop | ✅ |
| Speaker labels | [P] | You and Them come from separate tracks. Them is split into voices (FluidAudio diarization) and named from remembered voices and Teams signals (`SpeakerNaming`, `VoiceBook`). Names can be renamed and carried back to past Meetings | ✅ (beyond Granola) |
| Many languages (31 on desktop) | [H] | Parakeet v3 covers 25 languages and Whisper large-v3-turbo the rest. The Indian-language router sends Telugu and Hindi stretches to Indic-Transcribe-Flex (`IndicRouter`) | ✅ |
| Shared dictionary | [P] | Vocabulary (`Term: misheard, …`), AutoVocabulary, CTC rescoring (`VocabularyBooster`), and an LLM correction pass in the notes step. Local to this Mac | ✅ (no team sharing) |
| Remove lines from transcripts, delete Meetings | [E], [S] | Remove lines everywhere, with optional audio silencing (`Redaction.swift`). Delete moves to the Trash, with Restore | ✅ |

### 2.3 AI notes

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Notes ready when the meeting ends | [H] | The notes step in Processing (`NotesWriter`) runs right after Stop when a Notes backend is set | ✅ |
| **Your rough notes plus the transcript become better notes** | [H], [N] | You can type notes during the call (draft notes, plus prep notes from Up next). The notes step **ignores them**: it summarizes the transcript only | ❌ → [F1](#f1-enhance-my-notes) |
| **Understanding, not just transcribing** (intent, tone, emphasis) | [H] | The prompt asks for Summary, Decisions, Action Items and Open Questions. No signal about who stressed what, and no tone | 🟡 → [F2](#f2-notes-that-understand) |
| Edit notes afterwards | [N] | `NotesPane` is editable. Edits go to `edited-notes.json` and survive re-processing | ✅ |
| **Note templates** | [P], [D] | One global prompt (`Settings.notesPrompt`) | ❌ → [F3](#f3-templates) |
| Regenerate notes (optionally with another template) | [D] | `oats notes <id>` and Re-process exist. No button in the Meeting window | 🟡 → [F3](#f3-templates) |
| Choose the model | [P] | Any preset or model through the Notes backend | ✅ (beyond Granola) |
| Bring your own model | [S] says Granola can't | Yes: any OpenAI-compatible endpoint or a local model | ✅ (beyond Granola) |

### 2.4 Chat / Ask

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Ask about one meeting | [C] | Only from outside, through Claude plus the BettrOats MCP server | ❌ in the app → [F4](#f4-ask-about-a-meeting) |
| Ask during a meeting (live) | [C] | MCP `get_live_transcript` from outside | ❌ in the app → [F6](#f6-ask-during-a-meeting) |
| Ask across a folder or across all meetings | [C] | MCP `search_meetings` from outside | ❌ in the app → [F5](#f5-ask-across-meetings) |
| Answers cite the meeting and the moment | [M] | Nothing | ❌ → [F4](#f4-ask-about-a-meeting) |
| Recipes: saved prompts, "/" in chat, shareable | [C], [P] | Nothing | ❌ → [F7](#f7-recipes) |
| Write from conversations: email, proposal, PRD, brief | [C] | Non-AI follow-up email draft (`MeetingText.followUpEmail`) and Copy action items | 🟡 → [F8](#f8-ai-follow-ups) |

### 2.5 Follow-ups and briefs

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Follow-up email drafted | [I], [P] | `AfterMeetingBar` "Draft follow-up email": a template built from notes and tasks, opened in Mail or `mailto:`, never sent | 🟡 → [F8](#f8-ai-follow-ups) |
| Next steps for Slack | [C] | Copy for Teams (plain text) | 🟡 → [F8](#f8-ai-follow-ups), [F12](#f12-integrations) |
| Pre-meeting brief: who's coming, what was said last time, what matters now | [H], [E], [P] | Up next has prep notes you write yourself. People knows past Meetings per person. Nothing pulls them together | ❌ → [F9](#f9-pre-meeting-brief) |
| Agent brief (role, priorities, people, projects, glossary) | [D] | Vocabulary and VoiceBook hold part of this | ❌ → [F9](#f9-pre-meeting-brief) (`about-me.md`) |

### 2.6 History, search and folders

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Search the meeting history | [H], [N] | Find within one transcript (⌘F). Cross-meeting search only through MCP `search_meetings` | 🟡 → [F10](#f10-search-everything) |
| Unlimited history | [P] | Everything stays on disk | ✅ |
| Folders (private and shared) | [P], [N], [D] | Day groups and a People filter. No folders | ❌ → [F11](#f11-folders) |
| People view | — | People filter (`SidebarSections.swift`, `PeopleIndex`) | ✅ (beyond Granola) |
| Shared-screen snapshots as meeting attachments | [D] (`get_meeting_attachment`) | Teams call-window snapshots in `screens/`, shown as a strip (`ShareSnapshots.swift`, `ScreenStrip.swift`). Not exposed through MCP | 🟡 → [F13](#f13-mcp-parity) |

### 2.7 Sharing and integrations

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Private by default, share per note | [H], [S] | Local files. Copy Notes, Copy Transcript, Copy for Teams, share sheet (`MeetingShare.swift`) | ✅ (no web links) |
| Share link / web view of a note | [D] | None | ⛔ (needs a server; see §5) |
| Slack: post notes to a channel, auto-post from a folder | [I] | None | ❌ → [F12](#f12-integrations) |
| Notion: send notes to a database | [I] | None | ❌ → [F12](#f12-integrations) |
| CRM (HubSpot, Salesforce, Attio, Affinity, Pipedrive) | [I] | None | ❌ → [F12](#f12-integrations) (through webhook/Zapier first) |
| Zapier, "8,000+ apps" | [I] | None (webhooks were removed in ADR 0001) | ❌ → [F12](#f12-integrations) |
| Linear/Jira issues from action items | [I] | Copy action items | ❌ → [F12](#f12-integrations) |
| Gmail drafts | [I] | Mail compose / `mailto:` | ✅ (equivalent) |
| Public API | [P] | The `oats` CLI and the MCP server | 🟡 (local) |

### 2.8 MCP server

| Granola tool ([D]) | BettrOats `oats mcp` (`OatsCore/MCPServer.swift`) | Status |
|---|---|---|
| `search_meetings` (topic, date, attendee, folder) | `list_meetings {query, since, limit}` (title/participant match) | 🟡 |
| `search_transcripts` (passages with timestamps) | `search_meetings {query, limit}` returns matching lines grouped per Meeting | 🟡 (no timestamps/ids per hit) |
| `get_meetings` (details, notes, summary, folders) | `get_meeting {id or "latest"}` returns the whole Meeting file | ✅ |
| `get_meeting_transcript` (full or around a passage) | Part of `get_meeting` | 🟡 |
| `get_meeting_attachment` (screens, photos) | None | ❌ |
| `list_meeting_folders`, folder write tools | None | ❌ (after F11) |
| `list_templates` | None | ❌ (after F3) |
| `get_agent_brief` | None | ❌ (after F9) |
| `update_meeting_title`, `update_private_notes`, `update_summary`, `generate_summary` | None (read-only by design) | ❌ (opt-in) |
| `create_meeting_note_from_transcript` (import) | Audio import by drag and drop; no text import | ❌ |
| Live transcript | `get_live_transcript {last_minutes}` | ✅ (beyond Granola) |
| One-click install in Claude app / Claude Code | Settings › Notes › Claude section (`ClaudeConnection.swift`) | ✅ |
| Remote HTTP + OAuth for ChatGPT/Gemini/Copilot | stdio only | ⛔ (local; see §5) |

Also a bug: `oats mcp` ignores `OATS_MEETINGS_DIR`, so it can't be tested against a demo store. Fix it in [F13](#f13-mcp-parity).

### 2.9 Other products

| Granola feature | Source | BettrOats today | Status |
|---|---|---|---|
| Voice typing into any app, using names and jargon from your meetings | [V] | None. The pieces exist: on-device Parakeet, Vocabulary, Accessibility permission, global hotkeys | ❌ → [F15](#f15-voice-typing) |
| Workspace, SSO, SCIM, audit, admin, analytics, billing | [E], [P] | None | ⛔ |
| SOC 2, HIPAA, hosted storage | [S], [E] | Not applicable: data stays on the Mac | ⛔ |

---

## 3. Designs for what's missing

Each design names its files and types. "Core" means `OpenOats/Sources/OatsCore`, "App" means `OpenOats/Sources/OpenOats`, "CLI" means `OpenOats/Sources/oats`. Every core type gets tests in `OpenOats/Tests/OatsCoreTests` using `StubHTTP.swift` for backends and `Fixtures.swift`'s `Workspace` for Meeting folders.

### Shared foundation: the AI runner

Most features below need the same pieces, so build them once (step A1).

- **Core `AIRequest` / `AIAnswer`** (new `OatsCore/AIRequest.swift`):
  - `AIRequest{kind: .ask|.recipe|.notes|.brief, question, scope: AIScope, recipe: Recipe?, meetingIDs, liveID?}`.
  - `AIAnswer{text, citations: [Citation], model, startedAt, finishedAt}`.
  - `Citation{meetingID, title, time: TimeInterval?, quote}`.
- **Core `AIContext`** (new `OatsCore/AIContext.swift`): builds the prompt from Meetings.
  - Uses the Meeting file's notes and transcript, via `MeetingLibrary` and `MeetingText`.
  - Each transcript line is labelled `[m3 00:12:41] Jane Cooper: …`, so the model can cite `[m3 00:12:41]`. Citations are parsed back with `Citation.parse(_:)` and checked against real lines; drop any that don't match.
  - Fits the backend's `contextTokens`. For one Meeting, send it whole, or map-reduce it like `NotesWriter` does for long transcripts. Across Meetings, retrieve first (below).
- **Retrieval, no embeddings at first.** Extend `MeetingLibrary.search` to return scored passages: line index, time, ±3 lines of context, and BM25-style scoring over words. Filters: date range, person (from `PeopleIndex`), folder (F11). Take the top passages up to the token budget.
  - Phase 2, optional: on-device sentence embeddings with Apple's `NaturalLanguage` (`NLEmbedding.sentenceEmbedding`). No new dependency, computed in the child, stored per Meeting in `embeddings.bin`.
- **Streaming:** add `func stream(system:user:) -> AsyncThrowingStream<String, Error>` to `NotesBackend`, with a default implementation that calls `complete` once. Implement real streaming in `OpenAICompatibleNotes`, `AnthropicNotes` and `GeminiNotes` (SSE; `Cloud.swift` `CloudClient` handles retries).
- **CLI `oats ask`** (new `Sources/oats/AskCommand.swift`):
  - Input: an `AIRequest` as JSON on stdin, after the `PassedSecrets` line.
  - Output: JSON lines on stdout: `{"delta":"…"}` while streaming, then `{"answer":{…}}`, or `{"error":"…"}`.
  - Saves the conversation when asked to (below).
- **App `AskSession`** (new `App/AskSession.swift`, `@MainActor ObservableObject`):
  - Starts the child through `AppModel.oatsChild("ask")` with stdout piped instead of `/dev/null`. Add a variant of `oatsChild` that keeps stdout; this is a small, additive change.
  - Publishes `deltas`, the final answer and errors. Cancel kills the child.
- **Storage:** conversations go in the Meeting folder, as `chat/<timestamp>.json` (`[ChatTurn{role, text, citations, at}]`). Cross-meeting chats go in `<Meetings root>/.chats/`, a hidden folder beside the Meeting folders like `.prep/`; `MeetingStore.list()` ignores folders without `meeting.json`.

### F1. Enhance my notes

What Granola does [H], [N]: the notes you jot become the skeleton, and the AI fills each point in from the transcript.

- **Core:** `NotesWriter.step` takes the user's notes as extra input. These are the `edited-notes` checkpoint as it was at Stop, including prep notes applied by `applyPrep`, and the draft notes typed during the call.
  - Add a section to the prompt: "The user's own notes are below. Keep every point they wrote, in their order, as the outline. Expand each from the transcript; add what they missed under the headings."
  - Save the result as `notes.json` as today. The user's original stays in a new `user-notes.json` checkpoint, so it is never lost.
  - The Meeting file's notes become the enhanced notes, unless the user edits them afterwards (the existing `edited-notes` rule).
- **App:** in `NotesPane`, show a "Your notes / Enhanced" segmented switch when `user-notes.json` exists (the two views can sit side by side in a wide window).
- **Acceptance:**
  - A unit test with a stub backend: the user's notes reach the prompt, `user-notes.json` is written, and re-processing keeps it.
  - With backend `none`, nothing changes.

### F2. Notes that understand

What Granola does [H]: captures intent, tone and what was stressed, not just a summary.

- **Core:**
  - Give the notes prompt a per-line signal in the transcript it sees. Mark lines as `(long turn)`, `(repeated 3×)` and `(questions)`, computed from the transcript: turn length, repeated terms across speakers, question marks.
  - Also mark interruptions/overlaps from track timing: You and Them overlapping within 0.5 s.
  - Optionally add loudness emphasis: RMS per turn from the `.m4a`/`.pcm`, measured in the `oats` child (OatsCore already reads PCM for silencing). Mark the top 10% as `(emphatic)`.
  - Add prompt sections "What mattered most to each person" and "Tone & concerns" (both dropped when empty).
- **Acceptance:**
  - A unit test checks the annotations on a fixture transcript.
  - The default prompt is unchanged unless a template asks for the new sections, so existing users see no surprise. Put them in the "Detailed" template from F3.

### F3. Templates

What Granola does [P], [D]: notes in a chosen shape, such as 1:1, customer call or stand-up, chosen per meeting, with the option to regenerate.

- **Core** (new `OatsCore/Templates.swift`):
  - `NoteTemplate{id, name, prompt, sections: [String], builtIn: Bool}`.
  - Built-ins: General (today's `NotesWriter.defaultPrompt`), 1:1, Customer call, Stand-up, Interview, Detailed (F2 sections).
  - User templates are Markdown files in `~/Library/Application Support/OpenOats/Templates/*.md`. Frontmatter holds `name`, `sections`; the body is the prompt. They can be edited in any editor, and so shared by copying a file.
  - `Settings.defaultTemplate: String?`.
  - `MeetingStatus.template: String?` is chosen per Meeting. It can come from calendar title rules later: `TemplateRule{titleContains, template}` matched at Stop beside `nameFromCalendar`.
  - `NotesWriter.step(template:)`.
- **CLI:** `oats notes <id> --template <id>` (extend `NotesCommand.swift`). This regenerates notes and writes them through the existing `edited-notes`-aware path. If the user edited the notes, keep the edit, add the new notes as a version, and ask in the UI which to keep.
- **App:**
  - A "Regenerate notes ▾" menu in the Meeting toolbar ⋯ menu, listing the templates (new `App/NotesTemplates.swift`).
  - A Settings › Notes › Templates list: add, duplicate, reveal in Finder, set default.
- **MCP:** `list_templates`, plus `generate_notes {id, template}` as an opt-in write tool (F13).
- **Acceptance:**
  - Tests: template parsing, selection rules, `oats notes --template` against a stub backend writes the notes, and an edited file is never overwritten.

### F4. Ask about a meeting

What Granola does [C], [M]: chat beside a meeting's notes, with answers that point to the moment.

- **App:** an "Ask" panel in `MeetingDetail`, a third pane beside Notes and Transcript in a wide window, or a sheet in a narrow one (new `App/AskPane.swift`).
  - A text field with suggestions: "What did Jane Cooper commit to?", "Summarize the decisions", "What questions were left open?".
  - Answers stream in. Citations show as chips (`12:41`). A click scrolls the transcript to that line and plays from it, using `player.play(from:)` as `ScreenStrip` does.
  - History comes from `chat/*.json`.
- **Core/CLI:** the AI runner with `scope: .meeting(id)`.
- **Acceptance:**
  - Unit tests: prompt building with line labels, citation parsing (good, bad and hallucinated ids are dropped), chat persistence.
  - An offscreen snapshot (`BETTROATS_SNAPSHOTS_ONLY=features`) of the pane with a canned answer.

### F5. Ask across meetings

What Granola does [C]: ask across a folder, a person's meetings or all of them.

- **App:** an "Ask" window (⌘K from the Meetings window, and an item in the menu panel's ⋯).
  - The scope picker defaults to All, with This week, a person (from People) and a folder (F11) as options.
  - Answers carry citations as `Meeting title · 12:41`; a click opens that Meeting at that line.
  - Stored in `.chats/`.
- **Core:** retrieval in `MeetingLibrary` (foundation), with `AIScope{all, dateRange, person, folder, meetingIDs}`.
- **Acceptance:**
  - Tests: retrieval ranks the right passages on a 5-Meeting fixture (use demo names), scope filters work, and the token budget is respected.

### F6. Ask during a meeting

What Granola does [C]: ask "what did they just say about pricing?" mid-call.

- **Core:** `AIScope.live(id)` reads `live.jsonl`, the finals the `oats live` child already writes, through `MeetingLibrary.live()`.
- **App:** an "Ask" field in the Live transcript window, plus one row in the menu panel while recording. The answer appears in the same surface. It must not steal focus or appear in screen sharing: use `sharingType = .none`, as the subtitles do.
- **Budget:** the `oats ask` child runs only on demand and exits after answering, so recording CPU stays under 3%.
- **Acceptance:**
  - A test with a fixture `live.jsonl` covers prompt building.
  - Manual: an answer arrives while recording with `OATS_FAKE_CAPTURE=1` and a stub transcription.

### F7. Recipes

What Granola does [C], [P]: named, saved prompts you run with "/" in chat. Examples are "Coach me", "Write PRD" and "Follow-up email", and they can be shared.

- **Core** (new `OatsCore/Recipes.swift`):
  - `Recipe{id, name, prompt, scope: default AIScope, output: .chat|.clipboard|.email|.slack}`.
  - Built-ins: Follow-up email, Slack update, Brief me, Coach me, Write a PRD, Gather product feedback, What should I do next.
  - User recipes are Markdown files in `~/Library/Application Support/OpenOats/Recipes/`, in the same format as templates, so a file can be shared.
- **App:** typing "/" in any Ask field opens a recipe picker. Settings › Notes › Recipes lists them.
- **Acceptance:** tests for parsing and built-ins, and for running a recipe through the AI runner with a stub backend.

### F8. AI follow-ups

What Granola does [I], [C], [P]: follow-up emails, Slack next steps and briefs, grounded in what was said.

- **App:** `AfterMeetingBar` (`AfterMeeting.swift`) behaves differently depending on the backend:
  - **With a Notes backend:** "Draft follow-up email" runs the Follow-up email recipe and opens the result in Mail compose, through the existing `AfterMeetingBar.compose(to:subject:body:)`, which never sends.
  - **With backend `none`:** it keeps today's template draft.
  - **In both cases:** add "Slack update", which copies the text, or posts it after F12 with a confirm.
- **Acceptance:** with a stub backend, the email body is the model's text. With `none`, it is the template. Nothing is ever sent.

### F9. Pre-meeting brief

What Granola does [H], [E], [P]: before a meeting, a brief of who's coming, what was said last time, and what matters now.

- **Core** (new `OatsCore/Brief.swift`): `Brief.context(for event: CalendarEvent, people: PeopleIndex, library: MeetingLibrary)` finds:
  - past Meetings with the same attendees, matching attendee emails to names through a small `AttendeeMap` learned from calendar events and Teams rosters (`teams-signals.jsonl`);
  - open action items from those Meetings (`MeetingText.actionItems`);
  - the last Meeting's notes.

  It then runs the Brief me recipe. Optional `about-me.md` in Application Support holds your role, priorities, projects and glossary; it is the "agent brief" from [D] and is added to every AI prompt.
- **App:** a "Brief me" button in `PrepDetail` (`UpNext.swift`). The result is inserted at the top of the prep notes, so it goes into the Meeting when recorded (existing `applyPrep`). It can also run automatically 10 minutes before an event with a setting, but only if the backend is local or the user opted in.
- **Acceptance:** tests for picking past Meetings by attendee (demo names and emails at example.com) and for open-task carry-over.

### F10. Search everything

Search across all Meetings, without AI. This is cheap and also the basis for F5.

- **App:** a search field at the top of the Meetings sidebar.
  - Results are grouped per Meeting, with the matching lines and their times. A click opens the Meeting at the line, using the existing find/scroll in `TranscriptPane`.
  - Uses `MeetingLibrary.search`, run off the main thread.
  - Debounced at 200 ms.
- **Acceptance:** a unit test for scored search, and a snapshot of results on demo data.

### F11. Folders

What Granola does [P], [D]: put Meetings in folders, ask within a folder, auto-post a folder to Slack.

- **Core:**
  - `MeetingStatus.folders: [String]` (folder names).
  - The Meeting file frontmatter gets `tags:` with the folder names. It already supports `tags`, which keeps Obsidian and other tools in sync.
  - `MeetingStore.folders()` and `setFolders(_:for:)`, written through `Processing.editMeetingFile` so the unedited hash stays right.
- **App:**
  - A "Folders" sidebar section under People, in `SidebarSections.swift`.
  - Drag a Meeting onto a folder.
  - "Add to Folder ▸" in the actions menu.
  - Filtering works like People.
- **MCP:** `list_folders`; `add_to_folder` and `remove_from_folder` are opt-in write tools.
- **Acceptance:** tests that frontmatter `tags` round-trip, an edited Meeting file keeps its edits, and filtering works.

### F12. Integrations

What Granola does [I]: Slack, Notion, CRMs, Zapier, Linear/Jira. Build it as one generic sender plus thin presets.

- **Core** (new `OatsCore/Destinations.swift`):
  - `Destination{id, kind: .slackWebhook|.notion|.webhook|.linear|.jira, name, config}`. Secrets go in the Keychain, account `v2.destination.<id>`, through `SecretStore`.
  - `Payload{title, date, participants, notes, actionItems, transcript?, meetingID}`, built from `MeetingText`.
  - Senders:
    - **Slack** posts to an incoming webhook (mrkdwn).
    - **Notion** creates a page in a database (title, date, people as rich text, body blocks from the Markdown).
    - **Webhook** POSTs JSON, which covers Zapier and Make, and through them CRMs.
    - **Linear and Jira** create one issue per action item.
  - Sending runs in an `oats send <id> --to <destination>` child, with keys passed on stdin as for `process`.
- **App:**
  - "Send to ▸" in the actions menu and the after-meeting bar. It always shows a preview sheet with a Send button; never one click.
  - Settings › Integrations, a new tab in a new file, adds and tests destinations.
  - Folder rule: "Auto-send this folder to …". Off by default, and the user turns it on per folder.
- **Acceptance:**
  - `StubHTTP` tests per sender check the exact request bodies.
  - Nothing sends without a click or a user-made rule.
  - Secrets never appear in logs or `meeting.json`.

### F13. MCP parity

What Granola does [D]: the tool set listed in [§2.8](#28-mcp-server).

Changes to `OatsCore/MCPServer.swift`, with `MeetingLibrary` as the data layer:

1. **Fix:** honour `OATS_MEETINGS_DIR`, and `OATS_DEFAULTS_SUITE` for the notes folder, so the server can be tested on demo data.
2. **`search_transcripts {query, since?, person?, folder?, limit?}`:** passages with Meeting id, title, `HH:MM:SS` and ±2 lines, from the F10 scorer. Keep `search_meetings` as is for compatibility.
3. **`get_meeting_transcript {id, around?: "HH:MM:SS", lines?}`:** the whole transcript, or a window around a time.
4. **`get_meeting_attachment {id, time?}`:** the `screens/` PNGs as MCP image content (base64 `image/png`), listed when `time` is omitted. Only for Meetings that have them; the snapshots are off by default.
5. **`list_folders`**, **`list_templates`**, and **`get_about_me`** (F9's `about-me.md`).
6. **Opt-in write tools** behind a Settings switch, "Let AI apps edit Meetings", off by default and without `readOnlyHint`:
   - `update_meeting_title` writes through the rename path.
   - `update_notes {id, mode: append|prepend|replace, text}` writes the `edited-notes` checkpoint plus the Meeting file through `Processing.editMeetingFile`.
   - `add_to_folder`.
   - `generate_notes {id, template}` spawns `oats notes`.
   - `import_transcript {title, date, participants, transcript}` creates a done Meeting from text.
7. **Tests:** JSON-RPC round-trips for each tool on a `Workspace` fixture, and write tools are refused while the setting is off.

### F14. Self-recording parity checks

Already built. Make sure Self-recording Meetings, tagged `self-recording`, work with F1–F11: one speaker, You only. In templates, a "Voice memo" built-in fits them.

### F15. Voice typing

What Granola does [V]: hold a key and dictate into any app. Your meeting names and jargon are spelled right, and nothing you say is acted on.

- **CLI:** an `oats dictate` child keeps Parakeet loaded only while the key is held, plus about 30 s after. It reads the mic, applies `Vocabulary`, AutoVocabulary names and `VocabularyBooster`, and prints the text.
- **App:**
  - A hold-to-talk hotkey, configurable in Settings with no default (fn is hard to capture; offer ⌃⌥Space).
  - A small level indicator near the cursor, with `sharingType = .none`.
  - The text is pasted through the pasteboard plus a synthesized ⌘V (Accessibility is already granted). The previous clipboard is restored afterwards.
  - It is never active during a recording, so the mic is not shared.
- **Acceptance:**
  - Unit tests for vocabulary application on text.
  - A manual check in TextEdit. Never test it on the user's live screen without asking.

### F16. Let people know

What Granola does [H], [S]: a chat message and a watermark tell participants about the recording.

- **App:**
  - The call-start prompt (`CallStartPrompt.swift`) and the menu panel get "Copy recording notice". The text comes from Settings, e.g. "I'm recording this call for my notes with BettrOats; tell me if you'd rather I didn't."
  - An optional setting copies the notice automatically when recording starts, with a one-line toast.
  - Posting into Teams chat automatically is **not** done: it would mean driving another app's UI.
- **Acceptance:** the setting persists (`decodeIfPresent`, default off), and the notice is on the clipboard after Record.

---

## 4. Build order

Each step is one branch, a few commits, and ships on its own. Run `swift build && swift test --filter OatsCoreTests` after every step. Add offscreen snapshots for any UI.

| Step | What | Depends on | Acceptance checks |
|---|---|---|---|
| **A0** | ADR 0008 "AI on demand" + PLAN.md out-of-scope update | — | ADR states: AI only on request or at Processing; runs in `oats` children; text only; no resident models; budgets unchanged; sending needs a click |
| **N1** | F10 Search everything (no AI) | — | Scored search tests; sidebar search snapshot; opens Meeting at the line |
| **N2** | F11 Folders (no AI) | — | Frontmatter `tags` round-trip; edited files kept; sidebar section + filter snapshot |
| **N3** | F13 part 1: MCP fix `OATS_MEETINGS_DIR`, `search_transcripts`, `get_meeting_transcript`, `get_meeting_attachment`, `list_folders` | N1, N2 | JSON-RPC tests on a fixture store; image content returned for `screens/` |
| **N4** | F16 Recording notice | — | Setting persists; clipboard has the notice after Record |
| **A1** | AI runner foundation: `AIRequest`/`AIContext`/citations, `NotesBackend.stream`, `oats ask`, `AskSession` | A0 | Stub-backend tests for prompt building, citation parsing (bad ids dropped), streaming JSON lines; keys only via stdin |
| **A2** | F3 Templates + Regenerate notes | A0 | Template parsing; `oats notes --template`; never overwrites an edited file; Settings list snapshot |
| **A3** | F1 Enhance my notes | A2 | User notes reach the prompt; `user-notes.json` kept across re-processing; Your notes/Enhanced switch snapshot |
| **A4** | F4 Ask about a meeting | A1 | Pane snapshot with canned answer; citation click seeks player |
| **A5** | F7 Recipes + "/" picker | A1 | Built-ins load; user recipe file parsed; "/" picker snapshot |
| **A6** | F8 AI follow-ups (email, Slack update) | A5 | With stub: model text in compose; with `none`: template; never sends |
| **A7** | F5 Ask across meetings (⌘K) | A1, N1, N2 | Retrieval ranks right on a 5-Meeting demo fixture; scope filters; token budget |
| **A8** | F9 Pre-meeting brief + `about-me.md` | A5 | Past Meetings found by attendee; open tasks carried; brief lands in prep notes |
| **A9** | F6 Ask during a meeting | A1 | Fixture `live.jsonl` prompt test; no resident process while recording |
| **A10** | F2 Notes that understand (signals + Detailed template) | A2 | Annotation tests on a fixture; default prompt unchanged |
| **A11** | F13 part 2: `list_templates`, `get_about_me`, opt-in write tools | A2, A8 | Write tools refused while off; each write goes through `editMeetingFile` |
| **I1** | F12 Integrations: webhook + Slack first, then Notion, then Linear/Jira | A0 | `StubHTTP` body tests per sender; preview + Send only; Keychain secrets |
| **V1** | F15 Voice typing | — | Vocabulary tests; manual check in TextEdit only with the user's OK |
| **P1** | Optional: on-device embeddings for retrieval | A7 | Better recall than keyword search on the demo fixture; idle memory budget kept |

The non-AI steps N1–N4 are first: they are useful with backend `none` and make A7 and F13 easier.

---

## 5. Out of scope, and why

- **Mobile and Watch apps, Windows** [H], [P], [E]. BettrOats is a Mac app on macOS 26. A cheap substitute: put the notes folder in iCloud Drive and the Meeting files are readable on iPhone.
- **Accounts, team workspaces, SSO/SCIM, audit, admin, billing, analytics** [E], [P]. There is no server. "Shared folders" can be approximated with a notes folder in a shared drive.
- **Share links and web views of notes** [D]. These need hosting. Use the share sheet, Notion (F12), or a shared drive.
- **A remote MCP server over HTTP with OAuth** [D]. The local stdio server already works in Claude and Claude Code. A remote one would mean running a server.
- **Bot-joining, watermarking video** [H]. A local recorder doesn't touch the video stream. F16 covers the notice.
- **Hosted storage and compliance claims** [S], [E]. Data stays on the Mac. Only text goes to the Notes backend the user chose, and a local model keeps everything on the Mac.

---

## 6. Context for a fresh agent

### Repo and branches

- The repo root contains `OpenOats/`, the Swift package. Main working branch: **`live-transcript`**. Work on a new branch per step (e.g. `claude/granola-search`) and let the user merge.
- **The GitHub repo is public.** Never put real people's, clients' or meetings' names in code, tests, comments, commit messages, docs or images. **Demo names only: Jane Cooper, Marcus Lee, Alex Morgan** (Keycloak is fine as a demo product); emails at `example.com`.

### Build, test, install

```bash
cd OpenOats && swift build
```

```bash
cd OpenOats && swift test --filter OatsCoreTests
```

- `OatsCoreTests` is the fast suite, about 240 tests in 15 s; run it after every change. `OatsCaptureTests` is also fast.
- `OnDeviceGoldenTests` is slow and opt-in through env vars (`OATS_GOLDEN_CLIP`, `OATS_GOLDEN_NOTES=1`, `OATS_INDIC_*`). Don't run it unless asked.
- **Install** with `./scripts/install.sh` **from the repo root**. It signs with the self-signed "BettrOats Local" identity, quits the app, installs `/Applications/BettrOats.app` and opens it.
  - **Never sign ad hoc** (`codesign -s -`); it breaks Keychain and privacy permissions.
  - **Never reinstall during a recording.** `install.sh` aborts if any `meeting.json` says `recording`, but check first anyway.
  - If you are a side session, don't install at all: the main session merges and installs.

### Standing rules

- **Never `git push`** unless the user asks.
- Conventional commits (`feat(meetings): …`, `fix(speakers): …`), ending with the trailer:
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` (use the trailer for your own model).
- **Never capture the user's real screen** and **never open windows on their screen while they work.**
  - For UI checks, use the offscreen snapshot mode with demo data: `BETTROATS_SNAPSHOTS=<out dir> BETTROATS_SNAPSHOTS_ONLY=features OATS_MEETINGS_DIR=<demo Meetings dir> OATS_DEFAULTS_SUITE=<demo suite> OATS_FAKE_CAPTURE=1 .build/debug/OpenOats`. It draws with `cacheDisplay` and quits.
  - Add new views to `OpenOats/Sources/OpenOats/FeatureSnapshots.swift` (`pieces` for standalone views, `steps` for main-window states). Build demo Meetings with made-up names; `Voices.json` beside the demo Meetings dir keeps real remembered voices out.
- Don't touch real Meetings while one is recording.
- Use GLOSSARY.md vocabulary: Meeting, Call, Meeting file, Notes, Processing, Preset… (e.g. not "session").
- Keep edits to shared files (`AppModel.swift`, `MeetingsWindow.swift`, `SettingsView.swift`, `MenuView.swift`) small and additive. Put new UI in new files and logic in OatsCore with tests.
- Settings fields are added with `decodeIfPresent(...) ?? default` in `Settings.init(from:)` so old settings still load.
- Never overwrite an edited Meeting file. Write through `Processing.editMeetingFile` or the `-2` sibling rule.

### Where things live

| What | Where |
|---|---|
| SwiftPM targets | `OpenOats/Package.swift`: **OatsCore** (no deps; all logic), **OatsCapture** (audio capture, call watching, Teams Accessibility readers), **OatsOnDevice** (Parakeet/Whisper, live transcriber, diarization, Indic router; FluidAudio pinned exactly), **OatsObjC** (exception shim), **oats** (CLI and every child process), **OpenOats** (the SwiftUI menu-bar app "BettrOats"; does *not* link OatsOnDevice) |
| CLI commands | `OpenOats/Sources/oats/*Command.swift`, `main.swift`: `process`, `notes`, `live`, `draft`, `record`, `transcribe`, `recover`, `download`, `indic`, `mcp`, diagnostics (`calls`, `teams`, `echo`, `speakers`, `name`, `vocab`, `bench`) |
| How the app runs children | `AppModel.oatsChild(...)` in `OpenOats/Sources/OpenOats/AppModel.swift`; keys on stdin (`PassedSecrets`), `OATS_APP_CHILD=1`; queue in `ProcessingQueue` |
| Notes / AI backends | `OatsCore/Backends.swift` (`NotesBackend`, `NotesConfig`), `OpenAICompatibleNotes.swift`, `AnthropicNotes.swift`, `GeminiNotes.swift`, `Presets.swift`, `Cloud.swift`; prompt in `NotesWriter.swift` (`defaultPrompt`), override `Settings.notesPrompt` |
| Transcription | `OatsCore` cloud backends (OpenAI-style, ElevenLabs, AssemblyAI, Gemini) and `OatsOnDevice/OnDeviceTranscription.swift`; Indic in `OatsOnDevice/IndicRouter.swift`, `IndicFlex.swift` |
| MCP server | `OatsCore/MCPServer.swift` (stdio JSON-RPC, read-only tools `list_meetings`, `get_meeting`, `search_meetings`, `get_live_transcript`), data via `OatsCore/MeetingLibrary.swift`, install via `OatsCore/ClaudeConnection.swift` |
| Speakers | `OatsCore/Speakers.swift` (`VoiceBook`, `TeamsSnapshot`, `SpeakerNaming`, `NameFlow`), `OatsOnDevice/OnDeviceSpeakers.swift` |
| Meeting storage | `~/Library/Application Support/OpenOats/Meetings/<yyyy-MM-dd-HHmmss>-<hex>/`: `meeting.json` (`MeetingStatus`), tracks (`mic.pcm`/`system.pcm` → `.m4a`), checkpoints (`transcript.json`, `notes.json`, `edited-notes.json`, `draft-*.json`), `live.jsonl`, `teams-signals.jsonl`, `teams-titles.log`, `screens/`. Beside them: `.prep/`, `.recently-deleted.json`; `Voices.json` one level up |
| Meeting file | Markdown in the notes folder (default `~/Documents/OpenOats`), written by `OatsCore/MeetingFileWriter.swift`; format in `docs/meeting-format-spec.md` |
| Settings | UserDefaults `com.openoats.app`, key `v2.settings` (JSON `Settings` in `OatsCore/Settings.swift`); keys in the Keychain (service `com.openoats.app`) |
| Meetings window | `MeetingsWindow.swift` (`MeetingDetail`), `MeetingPanes.swift` (`NotesPane`, `TranscriptPane`), `MeetingAudio.swift` (`MeetingPlayer`, `AudioBar`), `SidebarSections.swift` (People), `UpNext.swift` (Up next, `PrepDetail`), `AfterMeeting.swift`, `MeetingShare.swift`, `TranscriptCleanup.swift`, `ScreenStrip.swift` |
| Calls and prompts | `OatsCapture/CallWatcher.swift`, `OatsCore` `CallDetector`/`CallApp`/`CallTitle`/`CalendarTitle`, app `CallStartPrompt.swift`, `CalendarTitles.swift` |
| Live transcript | `oats live` → `LiveSession` (`LiveTranscriptWindow.swift`), `SubtitleOverlay.swift`, `NotchView.swift` |
| Settings UI | `SettingsView.swift`, `LiveSettingsTab.swift`, `SpeakersSettings.swift`; model `SettingsModel.swift` |
| Snapshots (offscreen) | `Snapshots.swift`, `FeatureSnapshots.swift`, `MenuSnapshots.swift`, `SubtitleSnapshots.swift` |
| Decisions | `docs/adr/0001…0007`, `PLAN.md`, `GLOSSARY.md`, `README.md` |
| Test helpers | `OpenOats/Tests/OatsCoreTests/Fixtures.swift` (`Workspace`, fake tracks), `StubHTTP.swift` (fake backends) |

### Environment variables

- `OATS_MEETINGS_DIR`: the Meetings root, for demo data. `Voices.json` is read beside it.
- `OATS_DEFAULTS_SUITE`: a separate settings domain and Keychain service suffix.
- `OATS_FAKE_CAPTURE=1`: a test tone instead of the mic and system audio, with no call watching, live or draft.
- `OATS_FAKE_TRANSCRIPTION`: canned transcription.
- `BETTROATS_SNAPSHOTS`, `BETTROATS_SNAPSHOTS_ONLY`: offscreen snapshot modes (`menu`, `subtitles`, `features`, `about`).

### Known loose ends worth fixing on the way

- `oats mcp` ignores `OATS_MEETINGS_DIR` (fix in N3).
- `scripts/install.sh` checks for macOS 15, while the package requires 26.
- The README says 4 Settings tabs with Vocabulary under Notes; the app has 5, with Vocabulary under Transcription.
- The example frontmatter in `docs/meeting-format-spec.md` should use a demo name.
