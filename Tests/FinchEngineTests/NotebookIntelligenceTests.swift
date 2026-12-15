import Foundation
import Testing
@testable import FinchEngine

@Suite struct NotebookIntelligenceTests {
    @Test func aLocalOnlyMeetingCannotCrossTheProviderBoundary() async throws {
        var note = Meeting(title: "Private", origin: .room)
        note.localOnly = true
        let config = ModelConfiguration(provider: .codex, model: "gpt-6.3-astra")
        let engine = NotebookIntelligence(config: config) { _, _, _ in
            Issue.record("Called a remote model while offline")
            return ""
        }
        await #expect(throws: IntelligenceFailure.privacy) {
            _ = try await engine.summarize(note, options: .init(mode: .transcript))
        }
        await #expect(throws: IntelligenceFailure.privacy) {
            _ = try await engine.ask("Details?", about: [note], mode: .transcript)
        }
        note.localOnly = false
        await #expect(throws: IntelligenceFailure.privacy) {
            _ = try await engine.summarize(note, options: .init(mode: .device))
        }
    }

    @Test func theModelCannotInventOwnersOrCitations() async throws {
        var note = try TextImport.parse("Nina: I'll move the review to Tuesday.", title: "Test", extension: "txt")
        note.notes = "Do not send personal notes"
        let engine = NotebookIntelligence(config: .init(provider: .openRouter, model: "test")) { _, input, audio in
            #expect(audio == nil)
            #expect(!input.contains("personal notes"))
            #expect(input.contains("Tuesday"))
            return #"""
            {"overview":"Review moved by [[p1]].","items":[
                {"kind":"action","body":"Move the review","owner":"p1","line":1,"due":"Tuesday"},
                {"kind":"decision","body":"Run the review","owner":"p2","line":21}
            ]}
            """#
        }
        let result = try await engine.summarize(note, options: .init(mode: .transcript))
        #expect(result.items.count == 2)
        #expect(result.items[0].owner == "p1")
        #expect(result.items[0].citation == note.utterances[0].id)
        #expect(result.items[1].owner == nil)
        #expect(result.items[1].citation == nil)
        note.rename("p1", to: "Nia")
        #expect(note.render(result.overview) == "Review moved by Nia.")
    }

    @Test func everyPartOfLongTranscriptsSurvives() {
        let chunks = NotebookIntelligence.split(["abcd", "efg", "123456789012345", "last"], maxCharacters: 7)
        #expect(chunks.allSatisfy { $0.count <= 7 })
        #expect(chunks.joined().replacingOccurrences(of: "\n", with: "") == "abcdefg123456789012345last")
    }

    @Test func excludingNotesAlsoExcludesNotesBasedRecaps() async throws {
        var meeting = Meeting(title: "Public title", origin: .note)
        meeting.notes = "Do not send this private paragraph."
        meeting.recap = LocalExtract.recap(for: meeting)
        #expect(meeting.recap.overview.contains("private paragraph"))
        let engine = NotebookIntelligence(config: .init(provider: .openRouter, model: "test")) { _, input, _ in
            #expect(!input.contains("private paragraph"))
            return "No information."
        }
        _ = try await engine.ask("Which meeting?", about: [meeting], mode: .transcript)
    }
}
