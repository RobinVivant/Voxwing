import Testing
import Foundation
@testable import FinchEngine

@Suite struct SpeechAssemblyTests {
    @Test func identityIsNotAssumedFromTheInviteAlone() {
        let known = KnownVoice(name: "Ana", vector: [0.2, 0.4])
        let first = VoiceSpeaker(id: 1, embedding: [0.2, 0.4], profileID: known.id, similarity: 0.85)
        let second = VoiceSpeaker(id: 2)
        var record = Meeting(title: "Roadmap", origin: .call)
        record.invitees = ["Ana", "Pat"]
        let system = [
            VoiceLine(start: 2, end: 4, text: "Let's keep the launch date.", speakerID: 1),
            VoiceLine(start: 5, end: 8, text: "I'll start the review.", speakerID: 2),
        ]
        let microphone = [VoiceLine(start: 0, end: 1.5, text: "Who can do it?")]
        let draft = TranscriptAssembly.assemble(record, lines: [.microphone: microphone, .system: system],
                                                identities: [.system: [first, second]], profiles: [known])
        #expect(draft.speakers.count == 3)
        #expect(draft.speakers.first?.isMe == true)
        #expect(draft.speakers[1].suggestedName == "Ana")
        #expect(draft.speakers[1].name.isEmpty)
        #expect(draft.speakers.last?.suggestedName == nil)
        #expect(draft.enrollmentVectors.count == 1)
    }

    @Test func suggestionsFollowTheQuestionRatherThanTheRoster() {
        var record = Meeting(title: "Roadmap", origin: .room)
        record.invitees = ["Alex Grey", "Jordan Lime"]
        let input = [
            VoiceLine(start: 2, end: 4, text: "Jordan, can you check?", speakerID: 1),
            VoiceLine(start: 5, end: 8, text: "Yes, I'll try.", speakerID: 2),
        ]
        let draft = TranscriptAssembly.assemble(record, lines: [.microphone: input], identities: [:], profiles: [])
        #expect(draft.speakers.count == 2)
        #expect(!draft.speakers[0].isMe)
        #expect(draft.speakers[1].suggestedName == "Jordan Lime")
    }
}
