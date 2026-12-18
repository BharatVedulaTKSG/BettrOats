import Foundation
import OatsCore

/// One question to the Notes backend at a time, answered by an `oats ask` child that exits when it is done: the
/// answer so far while it streams, then the answer with its citations, or an error. Cancel stops the child.
@MainActor
final class AskSession: ObservableObject {
    /// The answer as it streams in.
    @Published private(set) var text = ""
    @Published private(set) var answer: AIAnswer?
    @Published private(set) var error: String?
    @Published private(set) var running = false
    /// When the question was sent, and how many Meetings the child sent it with (nil until it says).
    @Published private(set) var started = Date()
    @Published private(set) var meetings: Int?

    private var child: Process?
    private var reading: Task<Void, Never>?

    func ask(_ request: AIRequest) {
        cancel()
        text = ""
        answer = nil
        error = nil
        meetings = nil
        started = Date()
        running = true
        let output = Pipe(), input = Pipe()
        let process = AppModel.oatsChild(stdout: output, "ask")
        process.standardInput = input
        process.qualityOfService = .userInitiated // someone is waiting for it
        do { try process.run() } catch {
            self.error = "Couldn't start Ask: \(error.localizedDescription)"
            running = false
            return
        }
        child = process
        try? input.fileHandleForWriting.write(contentsOf: AppModel.shared.passedSecrets() + Data("\n\(request.json)\n".utf8))
        try? input.fileHandleForWriting.close()
        reading = Task {
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard let event = AskLine(json: line) else { continue }
                    if let delta = event.delta { text += delta }
                    if let answer = event.answer { self.answer = answer }
                    if let error = event.error { self.error = error }
                    if let meetings = event.meetings { self.meetings = meetings }
                }
            } catch {}
            guard !Task.isCancelled else { return }
            if answer == nil, error == nil { error = "Ask stopped before it answered." }
            running = false
            child = nil
        }
    }

    func cancel() {
        reading?.cancel()
        reading = nil
        child?.terminate()
        child = nil
        running = false
    }
}
