import Foundation

/// What changed, release by release, in plain words. Newest first. The About window lists it; What's New tours
/// the newest one.
struct Release: Identifiable {
    let date: String
    let title: String
    let items: [String]
    var id: String { date }

    static let all: [Release] = [
        Release(date: "2026-12-13", title: "Keys, usage and better notes", items: [
            "Add an API key in one click: Paste Key reads it from the clipboard, works out which service it belongs to and checks it right away. A saved key shows as sk-ant-…abcd, with Replace, Copy and Remove.",
            "Pick the notes model from the list your key can use, with Claude Opus 5.5 as the default. Test now says which model answered, how long it took and how many tokens it used, and explains any problem in plain words.",
            "See what notes cost in Settings → Notes: tokens and an estimated cost for this month, the last 30 days and each Meeting. With an Anthropic Admin key you also see your organisation's real usage and cost.",
            "Better notes: each action item and decision says when it was said, owners use the names from the call, and \"by Friday\" becomes a real due date. Self-recordings get an Ideas section, and very short or noisy calls get one honest line.",
        ]),
        Release(date: "2026-12-08", title: "Before, during and after the call", items: [
            "Up next: your next meetings sit at the top of the sidebar, by day, with who's coming, the call app and a Join button as they start. Open one early to jot prep notes, and they become the Meeting's notes when you record it.",
            "A small glass card asks to record a minute before a calendar meeting with a call link, and when a call starts. Record, not now, or never for that app.",
            "Calmer subtitles: lines stay put, only the new words fade in, and the oldest line dissolves at the top instead of the whole block jumping.",
            "A new menu bar panel with one clear action for each moment: Record when idle, a big Stop and your levels while recording.",
            "Screen video: Settings › Screen video films the Teams call window or your whole screen while recording, and the Meeting plays it back in step with the call. It costs next to nothing: only changes are filmed, five times a second at most, encoded by the Mac's media engine.",
            "Record yourself: a Self-recording takes your microphone only, from Record Yourself in the menu bar, ⌃⌥⌘M or File › Record Yourself. It's transcribed and written up like a meeting, and tagged Self-recording.",
            "Filter by person: the button beside the Meetings count shows only the Meetings someone was in.",
            "Name someone once and every past Meeting with their voice or their name in it is updated too.",
            "Vocabulary catches names heard as two words or spelled another way, so a product name comes out right.",
            "Copy notes, the transcript, or a clean version for Teams, or share the Meeting file.",
            "After a Meeting: copy its action items or open a follow-up email draft. Nothing is sent for you.",
            "Remove lines from a transcript everywhere they're kept, and deleted Meetings go to the Trash with Restore.",
            "Keep snapshots of what was shared on screen in a Teams call, if you turn it on in Settings.",
            "A sample Meeting to explore at the end of setup, and About BettrOats with this changelog.",
        ]),
        Release(date: "2026-12-07", title: "Meetings you can work in", items: [
            "Your notes and the conversation now sit side by side. Notes save as you type and stay put when a Meeting is processed again.",
            "Play the call back from the bar under the title. Scrub anywhere, skip 15 seconds, or listen at up to 2×. The line being said lights up, and any line plays from its time.",
            "Not sure who someone is? Open Speakers, hear a few seconds of their voice, and type their name.",
            "Settings → Speakers shows everyone BettrOats knows and what it keeps for each. Rename someone everywhere at once, merge two names for the same person, or forget a voice.",
            "Press ⌘F to find anything that was said.",
            "Telugu and Hindi are written in English letters, and plain English is no longer mistaken for either.",
            "Liquid Glass throughout. BettrOats now needs macOS 26.",
            "The menu bar panel always fits what's in it.",
        ]),
        Release(date: "2026-12-04", title: "Lighter and clearer", items: [
            "Move the pointer over the subtitles and the words under it fade, so you can see what's behind them.",
            "Live transcription uses far less battery: your Vocabulary is checked once per finished line, and only when it could change something.",
        ]),
        Release(date: "2026-12-03", title: "Names, languages and a warmer welcome", items: [
            "A new name, BettrOats, and a new oat-leaf icon.",
            "Telugu, Hindi, Tinglish and Hinglish, transcribed on this Mac.",
            "Speaker names appear live, and the people in each Meeting join your Vocabulary for it.",
            "A draft transcript is written during the call, so the Meeting file is ready sooner after Stop.",
            "Live text follows speech within half a second, and can live in the notch.",
            "The welcome tour plays a pretend call while you set up. Replay it any time from Settings.",
            "Words in your Vocabulary are spelled right, live and after the call.",
            "Settings, reorganised into General, Live, Transcription and Notes.",
            "Claude can read and search your Meetings. Add it from Settings.",
        ]),
        Release(date: "2026-12-02", title: "Live, and who said what", items: [
            "The live transcript appears as subtitles, styled your way in Settings → Live. Scroll back to catch what you missed.",
            "After the call, the other side is split into voices and named from the Teams call. Voices you've named are recognised next time.",
            "The other side's voice no longer leaks into your microphone track.",
            "Recording follows your Teams mute, stops when the call ends, and names the Meeting after the call.",
            "Choose the on-device speech model in Settings. Parakeet v3 is the default.",
            "A new glass menu bar panel.",
        ]),
        Release(date: "2026-11-16", title: "Where it started", items: [
            "BettrOats began as a fork of OpenOats 2: a minimal recorder that transcribes on your Mac after the call.",
        ]),
    ]

    /// "7 December 2026".
    var displayDate: String {
        // Read as a calendar day here, not as midnight in Greenwich, or it shows as the day before west of it.
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let day = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return date }
        return day.formatted(.dateTime.day().month(.wide).year())
    }
}
