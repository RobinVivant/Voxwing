import Testing
import Foundation
@testable import FinchEngine

@Suite struct AudioModelTests {
    @Test func clipIDsCannotAccidentallyIdentifyTheNextVoice() throws {
        let response = #"{"segments":[{"speaker":"A","start":2.5,"end":7,"text":"Welcome, everyone."},{"speaker":"B","start":10.2,"end":15,"text":"Good morning."}]}"#
        let first = try AudioTranscript.decode(response, range: 0..<12, clip: 0)
        let second = try AudioTranscript.decode(response, range: 12..<24, clip: 1)
        #expect(first.count == 2)
        #expect(first.last?.end == 12)
        #expect(first[0].speakerID != second[0].speakerID)
        #expect(second[0].start == 14.5)
        #expect(throws: IntelligenceFailure.invalidSummary) {
            _ = try AudioTranscript.decode(#"{"segments":[{"text":"lacks time"}]}"#, range: 0..<5, clip: 0)
        }
    }

    @Test func loopbackIsEligibleForRestrictedNotes() async throws {
        var note = Meeting(title: "Private", origin: .room)
        note.localOnly = true
        note.notes = "Keep this local."
        let engine = NotebookIntelligence(config: .init(provider: .localCompatible, model: "test")) { _, input, _ in
            #expect(input.contains("Keep this local."))
            return #"{"overview":"Make a decision offline.","items":[]}"#
        }
        let result = try await engine.summarize(note, options: .init(mode: .device, includeNotes: true))
        #expect(result.generatedBy == "test")
    }
}
