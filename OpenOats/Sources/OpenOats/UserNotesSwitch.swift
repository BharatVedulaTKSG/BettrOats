import SwiftUI

/// "Your notes / Enhanced": the notes typed before Processing (`user-notes.json`), read-only, beside the enhanced
/// Notes editor. Just the editor when there are none.
struct UserNotesSwitch<Editor: View>: View {
    let original: String?
    @State var mine = false
    @ViewBuilder let editor: Editor

    var body: some View {
        if let original {
            VStack(alignment: .leading, spacing: Theme.s2) {
                Picker("Notes", selection: $mine) {
                    Text("Your notes").tag(true)
                    Text("Enhanced").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if mine {
                    ScrollView {
                        Text(original).font(Theme.reading).foregroundStyle(Theme.ink).lineSpacing(5)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 5)
                    }
                    .scrollIndicators(.never)
                    .accessibilityLabel("Your notes")
                } else {
                    editor
                }
            }
        } else {
            editor
        }
    }
}
