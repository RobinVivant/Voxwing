import Foundation
import Testing
@testable import FinchVoices

struct AttributionTests {
    @Test func aReopenedMeetingRequiresEnoughDistinctSoloAudioFromOneVoice() {
        let analysis = VoiceAnalysis(
            speakers: [VoiceSpeaker(id: 1, embedding: [1]), VoiceSpeaker(id: 2, embedding: [2])],
            turns: [VoiceTurn(start: 0, end: 5, speakerID: 1),
                    VoiceTurn(start: 4, end: 9, speakerID: 2),
                    VoiceTurn(start: 7, end: 9, speakerID: 2)])
        func line(_ start: Double, _ end: Double) -> VoiceText {
            VoiceText(start: start, end: end, text: "")
        }
        #expect(analysis.enrollmentVector(for: [line(0, 2), line(1.5, 3.5)]) == [1])
        #expect(analysis.enrollmentVector(for: [line(5, 9)]) == [2])
        #expect(analysis.enrollmentVector(for: [line(0, 2), line(0, 2)]) == nil)
        #expect(analysis.enrollmentVector(for: [line(0, 4), line(6, 8)]) == nil)
        #expect(analysis.enrollmentVector(for: [line(4, 7)]) == nil)
        #expect(analysis.enrollmentVector(for: [line(7, 9)]) == nil)
        #expect(analysis.enrollmentVector(for: []) == nil)
    }

    private let overlap = VoiceAnalysis(
        speakers: [],
        turns: [
            VoiceTurn(start: 2, end: 4, speakerID: 2),
            VoiceTurn(start: 0, end: 2.5, speakerID: 1),
            VoiceTurn(start: 5, end: 7, speakerID: 1),
        ])

    @Test func preservesTimedWordsAndFlagsCrosstalkWithoutGuessing() {
        let words = [
            VoiceText(start: 0.1, end: 1, text: "Bonjour"),
            VoiceText(start: 2.1, end: 2.4, text: "oui,"),
            VoiceText(start: 2.4, end: 3.2, text: "demain."),
            VoiceText(start: 4.1, end: 4.6, text: "Is that"),
            VoiceText(start: 5.2, end: 5.8, text: "right?"),
        ]
        let lines = overlap.attribute(words)
        #expect(lines.map(\.speakerID) == [1, nil, 2, nil, 1])
        #expect(lines.map(\.overlap) == [false, true, true, false, false])
        #expect(lines.map(\.text) == words.map(\.text))
        #expect(lines.map(\.start) == words.map(\.start))
        #expect(lines.map(\.end) == words.map(\.end))
    }

    @Test func handoverIsDistinctFromCrosstalk() {
        let analysis = VoiceAnalysis(
            speakers: [],
            turns: [VoiceTurn(start: 0, end: 1, speakerID: 1), VoiceTurn(start: 1, end: 2, speakerID: 2)])
        let lines = analysis.attribute([
            VoiceText(start: 0.3, end: 1, text: "First."),
            VoiceText(start: 0.9, end: 1.1, text: "Um"),
            VoiceText(start: 1, end: 2, text: "Second!"),
        ])
        #expect(lines.map(\.overlap) == [false, false, false])
        #expect(lines.map(\.speakerID) == [1, nil, 2])
    }

    @Test func onlySuppressesConfidentCrossTrackEcho() {
        let remote = [
            VoiceLine(start: 1, end: 2, text: "OK.", speakerID: 1),
            VoiceLine(start: 3, end: 6, text: "Let's review the budget.", speakerID: 1),
        ]
        let mic = [
            VoiceLine(start: 1.05, end: 1.8, text: "OK", speakerID: 1),
            VoiceLine(start: 3.16, end: 6.1, text: "LET’S review the budget", speakerID: 1),
            VoiceLine(start: 3.4, end: 6.2, text: "Let's review the schedule", speakerID: 2),
            VoiceLine(start: 12, end: 16, text: "Let's review the budget!", speakerID: 1),
        ]
        #expect(VoiceLine.removingEcho(microphone: mic, remote: remote) == [mic[0], mic[2], mic[3]])
    }
}
