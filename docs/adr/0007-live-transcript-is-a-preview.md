# Live transcript is a preview, not the Transcript

This build adds the live captions ADR 0001 deferred. While a Meeting records, an `oats live <id>` child tails the
Mic track and System track files the Recorder already writes, cuts them into speech segments with Silero VAD and
transcribes each with Parakeet v3. The app shows the result in a Live transcript window. After Stop the child exits
and Processing runs exactly as before: the Meeting file still comes from the whole-track pass, so the live text is
only a preview and never reaches the Meeting file.

## Why a child that tails the track files

- **The Recorder stays untouched.** It already flushes both tracks to disk every 2 s (ADR 0004). Reading those files
  needs no new capture path, cannot slow capture down, and keeps the crash-safety guarantees as they are.
- **The app stays small.** The app target does not link the speech models; Processing already runs them in an
  `oats` child. The live child follows the same pattern: models load only in it, and it exits with the app.
- **A crash costs only the preview.** If the child dies, the recording carries on and the Meeting file is unaffected.

## How it works

1. `AppModel.start()` launches `oats live <meeting-id>` after the Recorder starts; `stop()` terminates it first.
2. The child polls each track file every 0.5 s and reads only the new bytes (16 kHz mono Int16).
3. Each track runs its own Silero VAD stream. A segment ends at the end of speech, or after 12 s of continuous speech.
   While someone is speaking, the open segment is re-transcribed about once a second as a partial line.
4. Each event is one JSON line on stdout: `{"kind":"partial"|"final","track":"mic"|"system","start":s,"end":s,"text":…}`.
   Finals are also appended to `live.jsonl` in the Meeting folder, so the window can reload them.
5. Mic-track finals that echo recent System-track speech are dropped with the same check Processing uses.
6. The child exits when the Meeting leaves `recording`, or when its parent exits.

## Limits

- Live text lags speech by about 2–3 s, because the Recorder flushes every 2 s.
- Parakeet only: a Meeting whose language Parakeet doesn't cover (Telugu, for example) gets no live preview, and its
  Meeting file still uses Whisper after Stop.
- Parakeet stays loaded for the whole call (roughly 0.5–1 GB), which breaks the "near-idle while recording" budget.
  Settings → General → "Show a live transcript" turns it off.

## Later

Splitting Them into named people (LS-EEND diarization on the System track, names from the calendar invite and from
voices remembered across Meetings) builds on the same child.
