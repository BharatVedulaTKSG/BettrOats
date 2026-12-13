# Notes prompt: old vs new

Six demo transcripts (made up, demo names only) are each run through the old default prompt (`live-transcript`)
and the new one (this checkout), with the same messages the app sends: the system prompt, then
"Recorded on …" and the transcript.

```bash
./compare.sh            # MODEL=claude-opus-5-5 ./compare.sh for another model
```

It runs through Claude Code's headless mode (`claude -p`, no tools, no API key), so it uses your Claude login.
Results go in `results/<case>.old.md` and `results/<case>.new.md`.

## What changed, case by case (claude-sonnet-5-5, 13 December 2026)

| Case | Old prompt | New prompt |
|---|---|---|
| 1 Named participants | Marcus Lee's task owned by `Them`. No times. Due dates left in the task text ("by Wednesday evening") | Owners use the transcript labels (`Marcus Lee`, `You`). Every task and decision carries its time. "Wednesday" becomes `[due:: 2026-12-09]` |
| 2 Speaker 1 / Speaker 2 | The firewall check owned by `Them`, although Speaker 2 said it | Owned by `Speaker 2`. "Next Tuesday" becomes 2026-12-15 |
| 3 Self-recording | Written as a meeting ("the speaker"). Ideas turned into to-dos | "You" throughout. Real to-dos are Action Items; ideas go in `## Ideas`. "By Friday" becomes 2026-12-11 |
| 4 Short and noisy | Makes up an Open Question about rescheduling | One honest sentence and nothing else |
| 5 Hinglish / Tinglish | Good English, but Alex Morgan and Speaker 1 both shown as `Them` | Same English, right owners, and each due date resolved (Thursday 2026-12-10, Friday 2026-12-11) |
| 6 `Them` unseparated | Fine, but no times. "By the twentieth" left as text | `[due:: 2026-12-20]`, with times. The other side is called "the other side" in sentences and `Them` only as owner |

Both prompts keep the Obsidian/Dataview task format. Only the new one fills `[due:: ]`, because the app now
tells the model the recording date. The old one could only copy relative dates ("tomorrow evening").
