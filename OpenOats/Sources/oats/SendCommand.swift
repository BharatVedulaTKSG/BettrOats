import Foundation
import OatsCore

/// `oats send <integration> <meeting id|test> [--items 1,3]`: sends a Meeting's Notes (or, for Linear and Jira, the
/// chosen action items) to one integration, then exits. The app runs it on a click, with the secret on stdin. Prints
/// one JSON line, an `IntegrationResult`; exits 1 when it failed.
func sendCommand(_ args: [String]) async -> Int32 {
    func finish(_ result: IntegrationResult) -> Int32 {
        print(result.json)
        return result.error == nil ? 0 : 1
    }
    guard args.count >= 2, let integration = Integration(rawValue: args[0]) else {
        return finish(IntegrationResult(error: "Send to what? One of: \(Integration.allCases.map(\.rawValue).joined(separator: ", "))."))
    }
    let s = settings.load().integrations
    let payload: IntegrationPayload
    if args[1] == "test" {
        payload = .test
    } else {
        let library = MeetingLibrary(store: meetingStore)
        guard let meeting = library.meeting(id: args[1]), let markdown = library.text(of: meeting) else {
            return finish(IntegrationResult(error: "That Meeting has no Meeting file yet."))
        }
        payload = IntegrationPayload(MeetingText(markdown: markdown), folders: meeting.folders, transcript: integration == .webhook && s.webhookTranscript)
    }
    let items = args.firstIndex(of: "--items").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        .map { $0.split(separator: ",").compactMap { Int($0) } } ?? Array(payload.actionItems.indices.map { $0 + 1 })
    let sender = IntegrationSender(settings: s, secret: settings.secrets.secret(integration.secretAccount))
    return finish(await sender.send(integration, payload, items: items))
}
