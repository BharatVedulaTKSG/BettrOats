import Foundation
import OatsCore

/// `oats ask`: answers a question about Meetings with the saved Notes backend, then exits. Reads an `AIRequest` as
/// JSON on stdin (after the keys line when the app runs it) and writes JSON lines on stdout: `{"delta":…}` while the
/// answer streams, then `{"answer":…}`, or `{"error":…}`. Saves the conversation when the request names one.
func askCommand() async {
    var input = ""
    while let line = readLine(strippingNewline: false) { input += line }
    let request = AIRequest(json: input)
    let saved = settings.load()
    await UsageLedger.$current.withValue(UsageLedger()) {
        await UsageLedger.$meeting.withValue(request?.scope.meetingID) {
            await Ask.run(request, library: MeetingLibrary(store: meetingStore), backend: settings.notesBackend(saved.notes),
                          aboutMe: AboutMe.text(), findByMeaning: saved.findByMeaning) {
                FileHandle.standardOutput.write(Data(($0.json + "\n").utf8))
            }
        }
    }
}
