import Foundation

/// Where Indic-Transcribe-Flex lives on this Mac, and the credit its licence asks the app to show. (The model itself
/// runs in `OatsOnDevice.IndicFlex`; the app only needs to know whether it's there.)
public enum IndicModelFiles {
    public static let credit = "Built with Indic-Transcribe-Flex from Bodhan AI / AI4Bharat."

    public static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/Models/Transcription/indic-flex", isDirectory: true)
    }

    /// The parts it can't run without.
    static let required = ["encoder", "decoder", "cross"].map { "coreml/\($0).mlpackage/Data/com.apple.CoreML/weights/weight.bin" }
        + ["native-assets/frontend.bin", "native-assets/tokenizer.json"]

    public static func isDownloaded(_ root: URL = directory) -> Bool {
        required.allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }
}
