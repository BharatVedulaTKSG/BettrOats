#!/usr/bin/env bash
# Writes notes for each demo transcript with the old and the new default prompt, through Claude Code's headless mode
# (your Claude login; no API key, no tools), into results/. Demo transcripts only. MODEL defaults to claude-sonnet-5-5.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MODEL="${MODEL:-claude-sonnet-5-5}"
mkdir -p "$HERE/results"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
for t in "$HERE"/transcripts/*.txt; do
  name="$(basename "$t" .txt)"
  for which in old new; do
    (cd "$WORK" && python3 "$HERE/prompts.py" "$which" user "$t" | claude -p --model "$MODEL" --tools "" --setting-sources local \
      --strict-mcp-config --no-session-persistence --system-prompt "$(python3 "$HERE/prompts.py" "$which" system)") \
      > "$HERE/results/$name.$which.md" &
  done
done
wait
ls "$HERE/results"
