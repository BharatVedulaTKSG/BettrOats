<p align="center">
  <img src="OpenOats/Sources/OpenOats/Assets/AppIcon.png" width="112" alt="" />
</p>

<h1 align="center">BettrOats</h1>

<p align="center">
  <b>Your calls, transcribed on your Mac: live, with names, and ready for Claude.</b><br />
  Built on <a href="https://github.com/yazinsai/OpenOats">OpenOats</a>.
</p>

<p align="center">
  <img src="docs/screenshots/meetings.png" width="900" alt="The BettrOats window: a meeting's transcript with each speaker named" />
</p>

BettrOats sits in your menu bar. When a call starts it asks to record. While you talk, a live transcript runs as
subtitles over your screen. When the call ends, the recording stops by itself and the transcript is written as a
markdown file, with each person's name on their lines. Then you can ask Claude about it.

Everything is transcribed on your Mac. Nothing is uploaded unless you choose a cloud service yourself.

## What it does

- **Live subtitles.** A movie-style transcript over every app, with older lines blurring away. Scroll back through
  what was said, then return to live. You set the font, size, colour, background and width. Subtitles are hidden from
  screen shares, and a menu bar switch turns them off mid-call.
- **On-device speech recognition.** Parakeet v3 by default, which is fast and covers 25 European languages. You can
  also pick Parakeet v2, Parakeet 110M, or Whisper large-v3-turbo (99 languages, including Telugu and Hindi).
- **Speakers by name.** After the call, the other side is split into separate voices. Each voice is named from
  Microsoft Teams: who was in the call, who was unmuted while it spoke, and the speaking ring around their tile.
  Voices you name are remembered, so people are recognised in later calls. Click a name to fix it, everywhere or
  only for some lines.
- **Teams-aware.** Meetings are titled from Teams ("Weekly Product Sync", "Call with Jane Cooper"), and the title
  updates when someone joins. Recording stops when the call ends. Your mic records silence while you're muted in
  Teams.
- **No echo.** Without headphones, your mic also picks up the other side through your speakers. BettrOats removes
  that echo, so their words don't show up a second time as yours.
- **Vocabulary.** Names and terms are spelled the way you write them, in the live transcript and the saved one.
  Parakeet is nudged toward them by sound, and anything still misheard is corrected by spelling. Each meeting adds
  its own names too: the people in the call, voices you've named, and unusual words in its title.
- **Telugu, Hindi, Tinglish and Hinglish.** Turn them on in Settings › Transcription. A sentence Parakeet is unsure of,
  or that comes out as English-sounding nonsense, is checked; Telugu or Hindi goes to Indic-Transcribe-Flex, which
  keeps English words in English letters. One-time download of about 1.2 GB.
- **Claude, built in.** One click connects BettrOats to the Claude app and Claude Code. Claude can then list, read and
  search your meetings and follow a live call. Ask things like "Summarise my last call" or "What did we decide about
  the release this week?"
- **Optional notes.** Turn on a notes service (Ollama, LM Studio, OpenAI, Anthropic, Gemini…) to add a summary,
  decisions and action items above the transcript.

## Install

**Requirements:** an Apple Silicon Mac with macOS 26 or later, and Swift 6.2 (from Xcode 26, or the Command Line
Tools: `xcode-select --install`). Some visual effects, like Liquid Glass and the Icon Composer icon, need macOS 26.

### With Claude Code (easiest)

Open [Claude Code](https://claude.com/claude-code) in a terminal and paste:

```text
Clone https://github.com/BharatVedulaTKSG/BettrOats into ~/BettrOats and run ./scripts/install.sh there.
If Swift or the Xcode Command Line Tools are missing, tell me how to install them first.
When BettrOats opens, tell me to follow its setup screens.
```

Claude Code clones the repository, builds the app, signs it and puts it in `/Applications`. The first build takes a
few minutes.

### By hand

```bash
git clone https://github.com/BharatVedulaTKSG/BettrOats ~/BettrOats
```

```bash
cd ~/BettrOats && ./scripts/install.sh
```

To update later, run `git pull`, then `./scripts/install.sh` again.

> [!NOTE]
> The install script signs BettrOats with a local certificate, "BettrOats Local", which it creates in your login
> keychain the first time it runs (macOS may ask for your password). macOS remembers permissions for each signer, so
> you only allow the microphone, Accessibility and Screen Recording once rather than after every update.

## First launch

BettrOats opens with a short setup over a blurred screen.

<table>
  <tr>
    <td><img src="docs/screenshots/onboarding-welcome.png" alt="Welcome: the BettrOats mark and the recording-consent checkbox" /></td>
    <td><img src="docs/screenshots/onboarding-permissions.png" alt="Permissions: microphone, system audio, Accessibility, Screen Recording, Calendars" /></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/onboarding-claude.png" alt="Claude: install for the Claude app and Claude Code" /></td>
    <td><img src="docs/screenshots/onboarding-vocabulary.png" alt="Vocabulary: names and terms, one per line" /></td>
  </tr>
</table>

| Permission | Why |
| --- | --- |
| Microphone | Records you. |
| System Audio Recording | Records the other side of the call, from whatever app plays it. |
| Accessibility | Reads the Teams meeting title, your mute button and who's in the call. Never the content of your chats. |
| Screen Recording | Sees the Teams speaking ring around a participant's tile. Images are measured and discarded, never saved. |
| Calendars (optional) | Names meetings after your calendar events when there's no Teams title. |

## Using it

1. **A call starts.** BettrOats asks whether to record. You can also click the menu bar leaves or press ⌃⌥⌘R.
2. **During the call.** Subtitles show what's being said about 2–3 seconds behind. Hover over them and scroll to read
   back.
3. **The call ends.** Recording stops by itself. A minute or so later the meeting is in the BettrOats window and in your
   notes folder as markdown, with names on the lines.
4. **Fix a name.** Click a speaker's name in the transcript. Choose a name to rename that voice everywhere (it's
   remembered for next time), or use **Only These Lines** when one label covers two people.

### Settings

<table>
  <tr>
    <td><img src="docs/screenshots/settings-general.png" alt="Settings, General: calls, microphone, speakers, permissions" /></td>
    <td><img src="docs/screenshots/settings-live.png" alt="Settings, Live: subtitle preview and style" /></td>
  </tr>
</table>

- **General:** notes folder, language, hotkey, calls and Teams titles, echo and mute, speakers, permissions.
- **Live:** turn the live transcript on or off, choose subtitles or a window, and style the subtitles with a live
  preview.
- **Transcription:** on-device (the default, audio stays on your Mac) or a cloud service, and the on-device model.
- **Notes:** an optional notes service, its prompt, your Vocabulary, and the Claude connection.

## Claude

BettrOats includes a [Model Context Protocol](https://modelcontextprotocol.io) server, `oats mcp`. Install it from
Settings › Notes › Claude, or during setup. It gives Claude four read-only tools:

| Tool | What it does |
| --- | --- |
| `list_meetings` | Recorded meetings, newest first, filtered by title, participant or date. |
| `get_meeting` | A meeting's full file: notes and transcript (`latest` for the newest). |
| `search_meetings` | Lines across every meeting that contain all the words of a query. |
| `get_live_transcript` | What's been said so far in the call being recorded right now. |

Claude reads the files on your Mac only when you ask it something. A meeting reaches Claude's servers only as part
of a conversation in which Claude reads it. For a space that's only about calls, make a Claude Project and ask it to
use BettrOats.

To add it to Claude Code by hand:

```bash
claude mcp add --scope user openoats -- /Applications/BettrOats.app/Contents/MacOS/oats mcp
```

## Privacy

- Recording, transcription, speaker separation and remembered voices all stay on your Mac. Remembered voices are
  voice signatures (numbers), not audio. Forget them any time in Settings.
- Audio, meetings and voices are stored in `~/Library/Application Support/OpenOats/`, and meeting files in the notes
  folder you choose.
- Nothing is sent anywhere unless you turn on a cloud transcription or notes service, or ask Claude about a meeting.
- **Recording consent is on you.** Many places require everyone's consent before a conversation is recorded. Tell
  people when you record them. BettrOats asks you to confirm this before your first recording.

## For developers

```bash
cd OpenOats && swift build && swift test      # build and run the tests
```

```bash
./scripts/install.sh                          # build, sign, install to /Applications
```

```bash
./scripts/make_screenshots.sh                 # regenerate docs/screenshots with demo data
```

```bash
cd OpenOats/Icon && python3 make_logo.py      # regenerate the icon's leaf layers
```

```
OpenOats/                     Swift package
  Icon/                       Icon Composer icon (AppIcon.icon) and the script that draws its leaves
  Sources/OatsCore/           Recorder, processing pipeline, speakers, vocabulary, MCP server, settings
  Sources/OatsOnDevice/       Parakeet / Whisper, the live transcriber, speaker separation, vocabulary boost
  Sources/OatsCapture/        Mic and system audio capture, Teams window reading
  Sources/oats/               The oats CLI (also the app's processing, live and MCP child)
  Sources/OpenOats/           The menu bar app (named BettrOats; the folder keeps upstream's name)
  Tests/                      Unit tests and opt-in on-device golden tests
scripts/                      Install, build, screenshots, packaging
docs/                         Meeting file format, ADRs, screenshots
```

Run `oats` with no arguments for its commands. Some are diagnostics, like `oats teams`, `oats echo <id>` and
`oats speakers <id>`.

BettrOats keeps OpenOats' bundle ID and data folders, so it reads the same settings and meetings as upstream
OpenOats 2.x. Don't run the two side by side.

## Credits

BettrOats is a fork of [OpenOats](https://github.com/yazinsai/OpenOats) by the OpenOats contributors, used under its
MIT License. The recorder, processing pipeline, meeting file format and much of the app are theirs. Upstream changes
are merged from the `upstream` remote (`git fetch upstream && git merge upstream/main`). Speech recognition and
speaker separation come from [FluidAudio](https://github.com/FluidInference/FluidAudio) and
[WhisperKit](https://github.com/argmaxinc/WhisperKit).

Built with Indic-Transcribe-Flex from Bodhan AI / AI4Bharat
([bodhan-ai/indic-transcribe-flex](https://huggingface.co/bodhan-ai/indic-transcribe-flex), from NVIDIA Canary-1B-v2),
via the CoreML port [Muesli-HQ/indic-transcribe-flex-coreml](https://huggingface.co/Muesli-HQ/indic-transcribe-flex-coreml).
The model is downloaded separately, with its licence, the Indic Open Model License v1.0.

## License

MIT. See [LICENSE](LICENSE).
