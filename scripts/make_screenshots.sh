#!/usr/bin/env bash
# Regenerates the README screenshots (docs/screenshots/*.png) from the installed BettrOats, with demo settings and
# a made-up Meeting, so no real names, folders or transcripts appear. Needs the Screen Recording permission for
# BettrOats, and quits a running BettrOats for the minute it takes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${APP:-/Applications/BettrOats.app}"
OUT="$ROOT/docs/screenshots"
SUITE="com.bettroats.screenshots"
DEMO="$(mktemp -d)"
trap 'rm -rf "$DEMO"; defaults delete "$SUITE" >/dev/null 2>&1 || true' EXIT

if grep -qs '"state" : "recording"' "$HOME/Library/Application Support/OpenOats/Meetings/"*/meeting.json; then
  echo "A meeting is being recorded. Stop it first."; exit 1
fi

# A made-up Meeting.
ID="2026-11-18-100012-demo"
mkdir -p "$DEMO/Meetings/$ID" "$DEMO/Notes"
FILE="$DEMO/Notes/2026-11-18-1000-weekly-product-sync.md"
cat > "$FILE" <<'MD'
---
schema: openoats/v1
title: "Weekly Product Sync"
date: 2026-11-18T10:00:12-05:00
duration: 32
participants:
  - You
  - Priya Raman
  - Marcus Lee
language: en
engine: parakeet-tdt-v3
---

# Weekly Product Sync

## Transcript

[00:00:04] **You:** Morning both. Shall we start with the release?

[00:00:09] **Priya Raman:** Sure. The Keycloak upgrade is done and the login flow passed QA yesterday.

[00:00:17] **Marcus Lee:** One thing left on my side: the export still times out for big workspaces.

[00:00:24] **Marcus Lee:** I'll move it to a background job, that should do it.

[00:00:31] **You:** Great. Can we still ship on Thursday?

[00:00:35] **Priya Raman:** If the export fix lands by Wednesday, yes.

[00:00:40] **You:** Let's do that. Marcus, ping me when it's up for review.

[00:00:44] **Marcus Lee:** Will do.
MD
cat > "$DEMO/Meetings/$ID/meeting.json" <<JSON
{"completedSteps":["transcribe","speakers","merge","notes"],"duration":1934,"endedAt":"2026-11-18T15:32:26Z",
 "interrupted":false,"language":"en","meetingFile":"$FILE","startedAt":"2026-11-18T15:00:12Z","state":"done",
 "title":"Weekly Product Sync","transcriptionBackend":"parakeet-tdt-v3"}
JSON

# Demo settings: a neutral notes folder and a sample Vocabulary.
SETTINGS='{"notesFolder":"file:///Users/you/Documents/BettrOats/","vocabulary":["Priya Raman","Marcus Lee","Keycloak: key cloak"],"liveTranscript":true}'
defaults write "$SUITE" v2.settings -data "$(printf '%s' "$SETTINGS" | xxd -p | tr -d '\n')"

if pgrep -x OpenOats >/dev/null; then osascript -e 'quit app id "com.openoats.app"' || true; sleep 2; fi
mkdir -p "$OUT"
BETTROATS_SNAPSHOTS="$OUT" OATS_DEFAULTS_SUITE="$SUITE" OATS_MEETINGS_DIR="$DEMO/Meetings" "$APP/Contents/MacOS/OpenOats" || true
open "$APP"
ls "$OUT"
