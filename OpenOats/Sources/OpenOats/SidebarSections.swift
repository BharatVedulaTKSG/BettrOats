import OatsCore
import SwiftUI

/// The sidebar's People: everyone in your Meetings and the voices you've named. Choosing someone shows only the
/// Meetings with them; choosing them again (or ✕) shows all.
struct PeopleSection: View {
    let people: [PeopleIndex.Person]
    @Binding var selected: String?
    @State private var showsAll = false
    static let collapsed = 4

    private var shown: [PeopleIndex.Person] {
        guard !showsAll, people.count > Self.collapsed + 1 else { return people }
        var top = Array(people.prefix(Self.collapsed))
        if let selected, !top.contains(where: { $0.name == selected }), let person = people.first(where: { $0.name == selected }) {
            top.append(person)
        }
        return top
    }

    var body: some View {
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    SidebarEyebrow(text: "People")
                    Spacer()
                    if people.count > Self.collapsed + 1 {
                        Button(showsAll ? "Show Less" : "Show All \(people.count)") { withAnimation(Theme.gentle) { showsAll.toggle() } }
                            .buttonStyle(.plain).font(Theme.caption.weight(.medium)).foregroundStyle(Theme.ink3)
                            .padding(.trailing, Theme.s3)
                    }
                }
                ForEach(shown) { person in
                    PersonRow(person: person, selected: selected == person.name) {
                        withAnimation(Theme.snappy) { selected = selected == person.name ? nil : person.name }
                    }
                    .transition(Theme.rise)
                }
            }
            .padding(.bottom, Theme.s2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meetings.people")
        }
    }
}

private struct PersonRow: View {
    let person: PeopleIndex.Person
    let selected: Bool
    let choose: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: Theme.s2) {
                Text(PersonRow.initials(person.name)).font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onFill)
                    .frame(width: 20, height: 20).background(Circle().fill(PersonRow.tint(person.name)))
                    .accessibilityHidden(true)
                Text(person.name).font(Theme.ui).foregroundStyle(Theme.ink).lineLimit(1)
                if person.remembered {
                    Image(systemName: "waveform").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink3)
                        .help("Voice remembered: recognised in your next Meetings")
                }
                Spacer(minLength: Theme.s1)
                if selected {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3).help("Show all Meetings")
                } else {
                    Text("\(person.meetings.count)").font(Theme.meta).monospacedDigit().foregroundStyle(Theme.ink3)
                }
            }
            .padding(.horizontal, Theme.s3).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.14) : Theme.ink.opacity(hover ? 0.04 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .accessibilityLabel("\(person.name), \(person.meetings.count) Meeting\(person.meetings.count == 1 ? "" : "s")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Shows all Meetings" : "Shows only Meetings with \(person.name)")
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
