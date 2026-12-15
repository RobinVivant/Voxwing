import AVFoundation
import Foundation
import Testing
@testable import FinchAudio

@Suite(.serialized)
struct SpeechTests {
    @Test func finalSegmentsNeverOverlapOrGoBackwards() throws {
        var timeline = SpeechTimeline(source: .system)
        let value = timeline.accept(" We can ", start: 5, end: 5.5, isFinal: false)
        let interim = try #require(value)
        #expect(interim.source == .system)
        #expect(interim.text == "We can")
        #expect(interim.isFinal == false)
        let final = timeline.accept("We can ship.", start: 5, end: 6, isFinal: true)
        let first = try #require(final)
        #expect(first.start == 5 && first.end == 6)
        #expect(timeline.accept("We can ship.", start: 5, end: 6, isFinal: true) == nil)
        let overlapping = timeline.accept("On Monday.", start: 5.9, end: 8, isFinal: true)
        let next = try #require(overlapping)
        #expect(next.start == 6)
        #expect(next.end == 8)
        #expect(timeline.accept(" ", start: 9, end: 12, isFinal: true) == nil)
        #expect(timeline.accept("Invalid", start: .nan, end: 12, isFinal: true) == nil)
    }

    @Test func normalizesHints() {
        let settings = SpeechSettings(hints: ["  Amari ", "Amari", "Finch ", "", "   "])
        #expect(settings.hints == ["Amari", "Finch"])
    }

    @Test func aRevisedHypothesisDoesNotMoveTheCursorBackward() {
        var timeline = SpeechTimeline(source: .microphone)
        let draft = timeline.accept("Hello", start: 5.2, end: 5.5, isFinal: false)
        let revision = timeline.accept("Hello there", start: 5.1, end: 6, isFinal: false)
        let final = timeline.accept("Hello there.", start: 5, end: 6.1, isFinal: true)
        #expect(draft?.start == 5.2)
        #expect(revision?.start == draft?.start)
        #expect(final?.start == draft?.start)
    }

    @Test func cancelledFileJobDoesNotStartAnalysis() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LocalSpeech.transcribe(
                file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                source: .system, settings: SpeechSettings()
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // Explicit opt-in. Requires an existing English US speech model and Samantha voice.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FINCHAUDIO_TEST_SPEECH"] == "1"))
    func transcribesSyntheticSpeech() async throws {
        let settings = SpeechSettings(locale: "en-US", hints: ["Monday"])
        try #require(await LocalSpeech.status(for: settings) == .installed)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try synthesize("Our next meeting is on Monday morning. We will discuss the project schedule.", to: url)
        let (stream, continuation) = AsyncStream<SpeechSegment>.makeStream()
        let results = try await LocalSpeech.transcribe(file: url, source: .microphone, settings: settings) {
            continuation.yield($0)
        }
        continuation.finish()
        var delivered: [SpeechSegment] = []
        for await segment in stream { delivered.append(segment) }
        #expect(delivered == results)
        let text = results.map(\.text).joined(separator: " ").lowercased()
        #expect(text.contains("monday"))
        #expect(text.contains("project"))
        #expect(results.allSatisfy { $0.isFinal && $0.source == .microphone && $0.start >= 0 && $0.end > $0.start })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FINCHAUDIO_TEST_SPEECH"] == "1"))
    func transcribesTwoLiveSourcesAcrossAPause() async throws {
        let settings = SpeechSettings()
        try #require(await LocalSpeech.status(for: settings) == .installed)
        let mic = try speechBlocks("We have a meeting on Monday. We will discuss the budget.", silence: 20)
        let remote = try speechBlocks("The project is ready for our customers. Please announce the software.", silence: 35)
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide, speech: settings)
        let quiet = [Float](repeating: 0, count: 1600)
        let length = max(mic.count, remote.count) + 10
        for i in 0..<length {
            if i == 10 {
                await recorder.setPaused(true)
                fixture.advance(30)
                await recorder.setPaused(false)
            }
            let time = fixture.time.load(ordering: .relaxed)
            fixture.microphone.ring.submit(i < mic.count ? mic[i] : quiet, at: time)
            let packet = i < remote.count ? remote[i] : quiet
            fixture.system.ring.submit(packet.flatMap { [$0, $0, $0] }, at: time)
            fixture.advance(0.1)
            await recorder.tick()
            try await Task.sleep(for: .milliseconds(25))
        }
        let output = await recorder.stop()
        #expect(output.warnings.isEmpty)
        #expect(output.duration == Double(length) / 10)
        var segments: [SpeechSegment] = []
        for await event in recorder.events {
            if case .transcript(let segment) = event { segments.append(segment) }
        }
        for source in AudioSource.allCases {
            let live = segments.filter { $0.source == source }
            let finals = live.filter(\.isFinal)
            let text = finals.map(\.text).joined(separator: " ").lowercased()
            #expect(text.contains(source == .microphone ? "monday" : "project"))
            #expect(live.contains { !$0.isFinal })
            let first = try #require(finals.first)
            let onset = source == .microphone ? 2.0 : 3.5
            #expect(abs(first.start - onset) < 0.75)
            #expect(finals.allSatisfy { $0.end <= output.duration + 0.1 })
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FINCHAUDIO_TEST_SPEECH"] == "1"))
    func cancellingDuringDeliveryCannotReturnAnApparentlyCompleteTranscript() async throws {
        let settings = SpeechSettings()
        try #require(await LocalSpeech.status(for: settings) == .installed)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try synthesize("We have a meeting on Monday.", to: url)
        let (ready, notify) = AsyncStream<Void>.makeStream()
        let (waiting, unblock) = AsyncStream<Void>.makeStream()
        let action = Task {
            defer { notify.finish() }
            return try await LocalSpeech.transcribe(file: url, source: .system, settings: settings) { _ in
                notify.finish()
                for await _ in waiting {}
            }
        }
        for await _ in ready {}
        action.cancel()
        unblock.finish()
        await #expect(throws: CancellationError.self) { try await action.value }
    }

    private func synthesize(_ text: String, to url: URL) throws {
        let voice = Process()
        voice.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        voice.arguments = ["-v", "Samantha", "-o", url.path]
        if url.pathExtension == "caf" { voice.arguments?.append("--data-format=LEI16@16000") }
        voice.arguments?.append(text)
        try voice.run()
        voice.waitUntilExit()
        try #require(voice.terminationStatus == 0)
    }

    private func speechBlocks(_ text: String, silence: Int) throws -> [[Float]] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try synthesize(text, to: url)
        let input = try AVAudioFile(forReading: url)
        let block = try #require(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 1600))
        var chunks = [[Float]](repeating: [Float](repeating: 0, count: 1600), count: silence)
        while input.framePosition < input.length {
            try input.read(into: block)
            let pcm = try #require(block.floatChannelData?[0])
            var chunk = Array(UnsafeBufferPointer(start: pcm, count: Int(block.frameLength)))
            chunk.append(contentsOf: repeatElement(0, count: 1600 - chunk.count))
            chunks.append(chunk)
        }
        return chunks
    }
}
