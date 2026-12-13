#!/usr/bin/env python3
"""Builds the Notes requests BettrOats would send for a demo transcript, with the old (live-transcript) or the new
default prompt: `prompts.py old|new system` prints the system prompt, `prompts.py old|new user <file>` the user message.
Reads the prompt straight from NotesWriter.swift (the new one from this checkout, the old one from git)."""
import re, subprocess, sys, datetime, pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = "OpenOats/Sources/OatsCore/NotesWriter.swift"

def swift_source(which):
    if which == "new":
        return (ROOT / SRC).read_text()
    return subprocess.run(["git", "-C", str(ROOT), "show", f"live-transcript:{SRC}"], capture_output=True, text=True, check=True).stdout

def prompt(which):
    src = swift_source(which)
    body = src.split('public static let defaultPrompt = """\n', 1)[1].split('\n    """', 1)[0]
    text = "\n".join(line[4:] if line.startswith("    ") else line for line in body.split("\n"))
    text = text.replace("\\\n", "")            # Swift: a trailing backslash joins the next line
    return text.replace('\\"', '"').replace("\\\\", "\\")

def system(which):
    title = ("Start your reply with one line `Title: <short meeting title>`, then the notes." if which == "old"
             else "Start your reply with one line `Title: <a specific title of at most eight words, no date>`, then the notes.")
    return prompt(which) + "\n\n" + title

def user(which, path):
    lines = pathlib.Path(path).read_text().strip().split("\n")
    recorded = datetime.datetime.fromisoformat(lines[0].split("recorded:", 1)[1].strip())
    transcript = "\n".join(lines[1:])
    head = "" if which == "old" else f"Recorded on {recorded.strftime('%A %-d %B %Y at %H:%M')}.\n\n"
    return f"{head}Here is the meeting transcript:\n\n{transcript}\n\nWrite the meeting notes:"

if __name__ == "__main__":
    which, part = sys.argv[1], sys.argv[2]
    sys.stdout.write(system(which) if part == "system" else user(which, sys.argv[3]))
