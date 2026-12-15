import Testing
import Foundation
@testable import FinchEngine
@testable import FinchAudio
@testable import FinchIntelligence
import Synchronization

@Suite struct AudioModelTests {
    @Test func untimedSpeechUsesTheClipClockAndWordSpeakersStaySeparate() throws {
        let plain = try SpeechResponse(["text": "Untimed text"])
        let timed = try AudioTranscript.decode(plain, range: 60..<90, clip: 2)
        #expect(timed == [VoiceLine(start: 60, end: 90, text: "Untimed text")])
        let response = try SpeechResponse(["words": [
            ["speaker": 1, "start": 0.1, "end": 0.3, "word": "Fresh"],
            ["speaker": 1, "start": 0.4, "end": 0.9, "word": "ideas."],
            ["speaker": 2, "start": 1.1, "end": 1.5, "word": "Indeed."],
        ]])
        let lines = try AudioTranscript.decode(response, range: 30..<32, clip: 1)
        #expect(lines.map(\.text) == ["Fresh ideas.", "Indeed."])
        #expect(lines.first?.start == 30.1 && lines.last?.end == 31.5)
        #expect(lines.first?.speakerID != lines.last?.speakerID)
    }

    @Test func liveProviderGetsOnlyTheConsentedClipAtItsTrueOffset() async throws {
        let clip = RecordedClip(source: .system, frame: 144_000, pcm: Data(repeating: 3, count: 32_000))
        var note = Meeting(title: "Private calendar event", origin: .call)
        note.notes = "Do not send this"
        let path = Mutex<URL?>(nil)
        let engine = NotebookIntelligence(config: .init(provider: .codex, model: "test")) { _, input, url in
            let url = try #require(url)
            #expect(try Data(contentsOf: url) == clip.wav)
            #expect(!input.contains("Private calendar event"))
            #expect(!input.contains("Do not send this"))
            path.withLock { $0 = url }
            return #"{"segments":[{"speaker":"A","start":0.2,"end":2,"text":"Hi!"}]}"#
        }
        note.localOnly = true
        await #expect(throws: IntelligenceFailure.privacy) { _ = try await engine.caption(clip, for: note) }
        #expect(path.withLock { $0 } == nil)
        note.localOnly = false
        let lines = try await engine.caption(clip, for: note)
        let line = try #require(lines.first)
        #expect(line.start == 9.2 && line.end == 10 && line.text == "Hi!")
        #expect(line.source == .system && line.isFinal)
        let url = try #require(path.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test func aBadLiveClipCannotOpenARequest() async throws {
        let empty = RecordedClip(source: .system, frame: 144_000, pcm: Data())
        let engine = NotebookIntelligence(config: .init(provider: .codex, model: "test")) { _, _, _ in
            Issue.record("No audio to send")
            return ""
        }
        let note = Meeting(title: "Test", origin: .room)
        await #expect(throws: IntelligenceFailure.noAudio) { _ = try await engine.caption(empty, for: note) }
    }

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
