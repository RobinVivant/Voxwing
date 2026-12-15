import FinchEngine
import Foundation
import Testing
@testable import Voxwing

struct AnswerCitationTests {
    @Test func onlyTimesInTheActualSelectedTranscriptsBecomeLinks() throws {
        let first = Example.review()
        var second = Meeting(title: "Long discussion", origin: .room)
        let speaker = second.addSpeaker()
        let phrase = Utterance(speaker: speaker, start: 4_520.5, end: 4_530, text: "After an hour.", track: .microphone)
        second.utterances = [phrase]
        let example = "Test it. [M1 18:31] Later [M2 1:15:20] Again [M1 18:31]. Unverified [M0 18:31], [M3 18:31], [M1 22:23], [M2 18:31]."
        let answer = Answer(question: "What?", response: example, records: [first, second], author: "Test")
        #expect(answer.sources.count == 2)
        let short = try #require(answer.sources["[M1 18:31]"])
        #expect(short.meeting == first.id && short.line == first.utterances[10].id)
        #expect(answer.sources["[M2 1:15:20]"]?.line == phrase.id)
        #expect(answer.references == [first.id, second.id])
        #expect(answer.sources["[M1 22:23]"] == nil)
    }

    @Test func anAmbiguousTimestampCannotPointAtTheWrongSpeaker() {
        var note = Example.review()
        note.utterances[1].start = note.utterances[0].start + 0.1
        let answer = Answer(question: "Test", response: "Possibly [M1 00:12] or [M1 00:99]", records: [note], author: "Test")
        #expect(answer.sources.isEmpty)
    }
}
