import AppKit
import OatsCore
import SwiftUI

/// Settings → Live: whether there is a live transcript, how it shows, and the look of the subtitles, with a preview.
struct LiveTab: View {
    @ObservedObject var model: SettingsModel

    private var style: Binding<SubtitleStyle> { $model.settings.subtitleStyle }

    /// "SF Pro" first, then the installed families.
    private static let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted()

    var body: some View {
        Form {
            Section {
                Toggle("Show a live transcript while recording", isOn: $model.settings.liveTranscript)
                    .accessibilityIdentifier("settings.liveTranscript")
                Picker("Show it as", selection: $model.settings.liveDisplay) {
                    Text("Subtitles").tag(LiveDisplay.subtitles)
                    Text("Window").tag(LiveDisplay.window)
                }
                .pickerStyle(.segmented)
                .disabled(!model.settings.liveTranscript)
            } footer: {
                Text("Transcribed on this Mac as people speak, about 2–3 seconds behind. The Meeting file is still written from the "
                    + "full recording. Subtitles float over every app and are left out of screen shares where macOS allows it; "
                    + "turn the live transcript off from the menu bar before sharing your whole screen to be sure.")
                    .foregroundStyle(.secondary)
            }
            if model.settings.liveDisplay == .subtitles {
                Section {
                    SubtitlePreview(model: model)
                        .listRowInsets(EdgeInsets())
                } header: { Text("Preview") }
                Section("Text") {
                    Picker("Font", selection: Binding { style.wrappedValue.fontFamily ?? "" } set: { style.wrappedValue.fontFamily = $0.isEmpty ? nil : $0 }) {
                        Text("SF Pro").tag("")
                        Divider()
                        ForEach(Self.families, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Weight", selection: style.weight) {
                        ForEach(SubtitleStyle.Weight.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    LabeledContent("Size") {
                        Slider(value: style.fontSize, in: 14...56, step: 1)
                        Text("\(Int(style.wrappedValue.fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    ColorPicker("Colour", selection: color(\.textColor), supportsOpacity: false)
                    Toggle("Show who is speaking (You / Them)", isOn: style.showSpeaker)
                }
                Section("Background") {
                    ColorPicker("Colour", selection: color(\.backgroundColor), supportsOpacity: false)
                    LabeledContent("Opacity") {
                        Slider(value: style.backgroundOpacity, in: 0...1)
                        Text("\(Int(style.wrappedValue.backgroundOpacity * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Section("Layout") {
                    Picker("Position", selection: style.position) {
                        Text("Bottom").tag(SubtitleStyle.Position.bottom)
                        Text("Top").tag(SubtitleStyle.Position.top)
                    }
                    .pickerStyle(.segmented)
                    Stepper("Lines on screen: \(style.wrappedValue.lines)", value: style.lines, in: 1...6)
                    Toggle("Blur older lines", isOn: style.blurOlderLines)
                    LabeledContent("Width") {
                        Slider(value: style.width, in: 0.3...0.95)
                        Text("\(Int(style.wrappedValue.width * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    LabeledContent("Hide after silence") {
                        Slider(value: style.hideAfter, in: 3...30, step: 1)
                        Text("\(Int(style.wrappedValue.hideAfter)) s").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    Button("Reset Subtitle Style") { model.settings.subtitleStyle = SubtitleStyle() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func color(_ path: WritableKeyPath<SubtitleStyle, String>) -> Binding<Color> {
        Binding { Color(hex: model.settings.subtitleStyle[keyPath: path]) } set: { model.settings.subtitleStyle[keyPath: path] = $0.hex }
    }
}

/// The subtitles over a stand-in desktop, with sample lines, redrawn as the style changes.
private struct SubtitlePreview: View {
    @ObservedObject var model: SettingsModel

    static let sample = [
        LiveLine(kind: .final, track: .system, start: 0, end: 3, text: "Morning everyone, let's go through the launch checklist."),
        LiveLine(kind: .final, track: .system, start: 3, end: 6, text: "Design wants the final review done by Friday."),
        LiveLine(kind: .final, track: .mic, start: 6, end: 9, text: "Sounds good. I'll finish the onboarding screens tomorrow."),
        LiveLine(kind: .partial, track: .system, start: 9, end: 11, text: "Great, can you share a demo on Thursday"),
    ]

    var body: some View {
        SubtitleView(session: .shared, settings: model, sample: Self.sample)
            .scaleEffect(0.55)
            .frame(height: 190)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32), Color(red: 0.42, green: 0.36, blue: 0.5)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipped()
            .accessibilityLabel("Subtitle preview")
    }
}
