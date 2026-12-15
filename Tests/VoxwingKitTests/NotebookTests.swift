import CryptoKit
import Foundation
import Testing
@testable import VoxwingKit

@Suite struct NotebookTests {
    @Test func correctingASpeakerChangesRenderedNotesAndExports() throws {
        var note = Meeting(title: "Budget review", origin: .call)
        let speaker = note.addSpeaker()
        let segment = Utterance(speaker: speaker, start: 72.25, end: 78, text: "I'll send the budget.", track: .system)
        note.utterances.append(segment)
        note.recap.overview = "The owner is [[\(speaker)]]."
        note.recap.items = [RecapItem(kind: .action, body: "Send the budget", owner: speaker, citation: segment.id)]
        note.rename(speaker, to: "Nina")
        #expect(note.render(note.recap.overview) == "The owner is Nina.")
        #expect(note.export(.markdown).contains("Nina"))
        #expect(note.export(.srt).contains("00:01:12,250 --> 00:01:18,000"))
        #expect(!note.export(.markdown).contains("[["))
        let second = note.addSpeaker(name: "Lee")
        note.mergeSpeaker(speaker, into: second)
        #expect(note.render(note.recap.overview) == "The owner is Lee.")
        #expect(note.recap.items.first?.owner == second)
        #expect(note.utterances.first?.speaker == second)
        #expect(note.speakers.count == 1)
    }

    @Test func authenticatedNotesSurviveRestartAndRejectWrongKeys() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let key = SymmetricKey(size: .bits256)
        let vault = try NotebookVault(directory: home, key: key)
        var first = Meeting(title: "Secret negotiation", origin: .room)
        first.state = .recording
        try vault.save(first)
        let second = Meeting(title: "Healthy", origin: .note)
        try vault.save(second)
        let data = try Data(contentsOf: vault.document(first.id))
        #expect(data.range(of: Data("Secret negotiation".utf8)) == nil)
        let fresh = try NotebookVault(directory: home, key: key)
        let loaded = try fresh.load()
        #expect(loaded.meetings.count == 2)
        #expect(loaded.meetings.first { $0.id == first.id }?.state == .interrupted)
        let other = try NotebookVault(directory: home, key: .init(size: .bits256))
        #expect(try other.load().unreadable.count == 2)
        try data.write(to: vault.document(second.id))
        #expect(try fresh.load().unreadable == [second.id])
        try vault.erase(first.id)
        #expect(!FileManager.default.fileExists(atPath: vault.directory(for: first.id).path))
    }

    @Test func privacyFlagsAlwaysWin() {
        var call = Meeting(title: "Planning", origin: .call)
        #expect(!call.agentReadable)
        call.shareWithAgents = true
        #expect(call.agentReadable)
        call.localOnly = true
        #expect(!call.agentReadable)
        call.localOnly = false
        call.state = .recording
        #expect(!call.agentReadable)
    }

    @Test func readableClockWithLongCalls() {
        #expect(ClockText.time(3662.87) == "1:01:02")
        #expect(ClockText.time(-1) == "00:00")
        #expect(ClockText.time(.nan) == "00:00")
    }
}
