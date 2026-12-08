import OatsCore
import SwiftUI

/// The sidebar header's people filter: everyone in your Meetings, most Meetings first. Choosing someone shows only
/// the Meetings with them; choosing them again, All Meetings, or the chip's ✕ shows all. The full list, with voices,
/// is Settings → People.
struct PeopleFilter: View {
    let people: [PeopleIndex.Person]
    @Binding var selected: String?

    var body: some View {
        if !people.isEmpty {
            Menu {
                Button { choose(nil) } label: {
                    if selected == nil { Label("All Meetings", systemImage: "checkmark") } else { Text("All Meetings") }
                }
                Section("With") {
                    ForEach(people) { person in
                        Button { choose(person.name) } label: {
                            let text = "\(person.name)  \(person.meetings.count)"
                            if selected == person.name { Label(text, systemImage: "checkmark") } else { Text(text) }
                        }
                    }
                }
            } label: {
                Image(systemName: selected == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(selected == nil ? Theme.ink3 : Theme.accent)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(QuietButtonStyle(square: true))
            .fixedSize()
            .help(selected.map { "Showing Meetings with \($0)" } ?? "Show only the Meetings with someone")
            .accessibilityLabel("Filter by person")
            .accessibilityValue(selected ?? "All Meetings")
            .accessibilityIdentifier("meetings.people")
        }
    }

    private func choose(_ name: String?) {
        withAnimation(Theme.snappy) { selected = selected == name ? nil : name }
    }
}

/// "With Jane Cooper ✕" under the header while the list is filtered to one person.
struct PersonFilterChip: View {
    let name: String
    let clear: () -> Void

    var body: some View {
        HStack(spacing: Theme.s1 + 2) {
            Text(PersonFilterChip.initials(name)).font(Theme.caption.weight(.bold)).foregroundStyle(Theme.onFill)
                .frame(width: 20, height: 20).background(Circle().fill(PersonFilterChip.tint(name)))
                .accessibilityHidden(true)
            Text("With \(name)").font(Theme.meta.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
            Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3) }
                .buttonStyle(.plain)
                .help("Show all Meetings")
                .accessibilityLabel("Show all Meetings")
        }
        .padding(.leading, 3).padding(.trailing, Theme.s2).frame(height: 26)
        .background(Capsule().fill(Theme.accent.opacity(0.14)))
        .accessibilityElement(children: .contain)
    }

    static func initials(_ name: String) -> String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter == true }
        return words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    /// One of the voice colours, the same for a name every time.
    static func tint(_ name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return Theme.voices[sum % Theme.voices.count]
    }
}

/// A sidebar group's small-caps label, as the day groups use.
struct SidebarEyebrow: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3)
            .padding(.horizontal, Theme.s3).padding(.top, Theme.s3).padding(.bottom, Theme.s1 + 2)
            .accessibilityAddTraits(.isHeader)
    }
}
