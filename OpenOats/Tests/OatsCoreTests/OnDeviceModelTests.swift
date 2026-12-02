import OatsCore
import Testing

/// The on-device model choice in Settings: what Automatic picks, and which languages each fixed model can do.
@Suite struct OnDeviceModelTests {
    @Test func automaticUsesParakeetForEuropeanLanguagesAndWhisperForTheRest() {
        #expect(OnDeviceModel.automatic(for: "en") == .parakeet)
        #expect(OnDeviceModel.automatic(for: "de") == .parakeet)
        #expect(OnDeviceModel.automatic(for: "te") == .whisper)
        #expect(OnDeviceModel.automatic(for: "hi") == .whisper)
    }

    @Test func englishOnlyModelsRefuseOtherLanguages() {
        #expect(OnDeviceModel.parakeetV2.handles("en"))
        #expect(!OnDeviceModel.parakeetV2.handles("fr"))
        #expect(!OnDeviceModel.parakeetSmall.handles("te"))
        #expect(OnDeviceModel.parakeet.handles("fr"))
        #expect(!OnDeviceModel.parakeet.handles("te"))
        #expect(OnDeviceModel.whisper.handles("te"))
    }

    @Test func onlyWhisperIsNotParakeet() {
        #expect(OnDeviceModel.allCases.filter { !$0.isParakeet } == [.whisper])
    }

    @Test func storedValuesStayStable() {
        // Saved in settings as `transcription.model`; renaming one would reset users to Automatic.
        #expect(OnDeviceModel.allCases.map(\.rawValue)
            == ["parakeet-tdt-v3", "parakeet-tdt-v2", "parakeet-tdt-ctc-110m", "whisper-large-v3-turbo"])
    }
}

/// Parakeet v3 is the default: nothing stored means v3, whatever the language; Automatic is a choice of its own.
@Suite struct OnDeviceModelDefaultTests {
    @Test func nothingStoredMeansParakeetV3() {
        #expect(OnDeviceModel.resolve(nil, language: "en") == .parakeet)
        #expect(OnDeviceModel.resolve(nil, language: "te") == .parakeet)
        #expect(OnDeviceModel.resolve("something-old", language: "en") == .parakeet)
    }

    @Test func automaticAndFixedChoicesResolve() {
        #expect(OnDeviceModel.resolve("automatic", language: "te") == .whisper)
        #expect(OnDeviceModel.resolve("automatic", language: "en") == .parakeet)
        #expect(OnDeviceModel.resolve("parakeet-tdt-v2", language: "en") == .parakeetV2)
        #expect(OnDeviceModel.resolve("whisper-large-v3-turbo", language: "en") == .whisper)
    }
}
