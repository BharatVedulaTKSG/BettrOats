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
                Toggle("Live transcript", isOn: $model.settings.liveTranscript)
                    .help("Transcribed on this Mac as people speak, about half a second behind. Hidden from screen shares where macOS allows.")
                    .accessibilityIdentifier("settings.liveTranscript")
                Picker("Show as", selection: $model.settings.liveDisplay) {
                    Text("Subtitles").tag(LiveDisplay.subtitles)
                    Text("Notch").tag(LiveDisplay.notch)
                    Text("Window").tag(LiveDisplay.window)
                }
                .pickerStyle(.segmented)
                .disabled(!model.settings.liveTranscript)
            }
            if model.settings.liveDisplay == .notch {
                Section {
                    NotchPreview(model: model)
                        .listRowInsets(EdgeInsets())
                }
                Section {
                    ColorPicker("Text colour", selection: color(\.textColor), supportsOpacity: false)
                    Toggle("Speaker names", isOn: style.showSpeaker)
                    LabeledContent("Black fade") {
                        Slider(value: style.notchFade, in: 0...1)
                        Text("\(Int(style.wrappedValue.notchFade * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    .help("How far the black from the notch reaches down the island before it fades into glass.")
                    LabeledContent("Hide after") {
                        Slider(value: style.hideAfter, in: 3...30, step: 1)
                        Text("\(Int(style.wrappedValue.hideAfter)) s").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
            }
            if model.settings.liveDisplay == .subtitles {
                Section {
                    SubtitlePreview(model: model)
                        .listRowInsets(EdgeInsets())
                }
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
                    Toggle("Speaker names", isOn: style.showSpeaker)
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
                    Stepper("Lines: \(SubtitleView.rows(style.wrappedValue))", value: style.lines, in: 1...4)
                        .help("Rows of text on screen. The row before them fades away above.")
                    LabeledContent("Width") {
                        Slider(value: style.width, in: 0.3...0.95)
                        Text("\(Int(style.wrappedValue.width * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    LabeledContent("Hide after") {
                        Slider(value: style.hideAfter, in: 3...30, step: 1)
                        Text("\(Int(style.wrappedValue.hideAfter)) s").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    Button("Reset Style") { model.settings.subtitleStyle = SubtitleStyle() }
                }
            }
        }
        .formStyle(.grouped)
        .settles(on: [model.settings.liveTranscript, model.settings.liveDisplay == .subtitles, model.settings.liveDisplay == .notch])
    }

    private func color(_ path: WritableKeyPath<SubtitleStyle, String>) -> Binding<Color> {
        Binding { Color(hex: model.settings.subtitleStyle[keyPath: path]) } set: { model.settings.subtitleStyle[keyPath: path] = $0.hex }
    }
}

/// The subtitles over a stand-in desktop, with sample lines, redrawn as the style changes.
struct SubtitlePreview: View {
    @ObservedObject var model: SettingsModel

    static let sample = [
        LiveLine(kind: .final, track: .system, start: 0, end: 3, text: "Morning everyone, let's go through the launch checklist."),
        LiveLine(kind: .final, track: .system, start: 3, end: 6, text: "Design wants the final review done by Friday."),
        LiveLine(kind: .final, track: .mic, start: 6, end: 9, text: "Sounds good. I'll finish the onboarding screens tomorrow."),
        LiveLine(kind: .partial, track: .system, start: 9, end: 11, text: "Great, can you share a demo on Thursday"),
    ]

    var body: some View {
        // Laid out at a screen's size, then scaled down, so the measure and wrapping are the real ones.
        let look = CaptionLook(model.settings.subtitleStyle)
        let width = SubtitleView.width(look), height = SubtitleView.height(look, rows: SubtitleView.rows(model.settings.subtitleStyle)) + 24
        let scale = min(0.6, 470 / width)
        SubtitleView(session: .shared, settings: model, sample: Self.sample)
            .frame(width: width, height: height)
            .scaleEffect(scale, anchor: .bottom)
            .frame(width: width * scale, height: max(120, height * scale + 16), alignment: .bottom)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32), Color(red: 0.42, green: 0.36, blue: 0.5)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipped()
            .accessibilityLabel("Subtitle preview")
    }
}

/// The notch island over a stand-in desktop, hanging from a stand-in notch.
private struct NotchPreview: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.55, green: 0.66, blue: 0.62), Color(red: 0.84, green: 0.88, blue: 0.80)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // The island lays out at full size; scaled down here, the outer frame keeps it from widening Settings.
            let notch = CGSize(width: 190, height: 32)
            let width = NotchView.openWidth(notch: notch)
            let height = NotchView.openHeight(notch: notch, look: .notch(model.settings.subtitleStyle))
            NotchView(session: .shared, settings: model, sample: SubtitlePreview.sample, notch: notch)
                .frame(width: width, height: height)
                .scaleEffect(0.66, anchor: .top)
                .frame(width: width * 0.66, height: height * 0.66, alignment: .top)
        }
        .frame(height: 140)
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityLabel("Notch preview")
    }
}
