import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import FinchAudio

struct LiveClipTests {
    @Test func modelClipsHaveTheSavedClockAndNeverIncludePausedOrMutedVoice() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        let output = Mutex<[RecordedClip]>([])
        try await recorder.start(folder: fixture.folder, target: .systemWide, clips: { clip in
            output.withLock { $0.append(clip) }
        })
        for _ in 0..<90 {
            fixture.send(mic: 0.25, system: 0.5)
            await recorder.tick()
        }
        await recorder.setPaused(true)
        fixture.send(mic: -1, system: -1)
        fixture.advance(10)
        await recorder.setPaused(false)
        await recorder.setMicrophoneMuted(true)
        for _ in 0..<10 {
            fixture.send(mic: -1, system: 0)
            await recorder.tick()
        }
        let duringCall = output.withLock { $0 }
        #expect(duringCall.count == 2)
        for _ in 0..<160 {
            fixture.send(mic: -1, system: 0.5)
            await recorder.tick()
        }
        let result = await recorder.stop()
        #expect(abs(result.duration - 26) < 0.01)
        let clips = output.withLock { $0 }
        let microphone = clips.filter { $0.source == .microphone }
        #expect(microphone.count == 1)
        #expect(clips.filter { $0.source == .system }.count == 3)
        for source in AudioSource.allCases {
            let input = try AVAudioFile(forReading: try #require(result.files[source]), commonFormat: .pcmFormatInt16, interleaved: false)
            for clip in clips.filter({ $0.source == source }) {
                #expect(clip.duration <= 15)
                let bytes = clip.wav
                #expect(bytes.starts(with: "RIFF".utf8))
                #expect(bytes.dropFirst(8).starts(with: "WAVE".utf8))
                let count = AVAudioFrameCount((bytes.count - 44) / 2)
                let sample = try #require(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: count))
                input.framePosition = Int64((clip.start * 16_000).rounded())
                var expected = Data()
                while expected.count < Int(count) * 2 {
                    try input.read(into: sample, frameCount: count - UInt32(expected.count / 2))
                    try #require(sample.frameLength > 0)
                    let pointer = try #require(sample.int16ChannelData?[0])
                    expected.append(Data(bytes: pointer, count: Int(sample.frameLength) * 2))
                }
                let actual = Data(bytes.dropFirst(44))
                #expect(expected == actual)
            }
        }
    }

    @Test func aSlowProviderCannotBufferTheWholeCall() async throws {
        let queue = LiveClipQueue()
        for i in 0..<60 {
            queue.send(RecordedClip(source: .system, frame: Int64(i * 16_000), pcm: Data(repeating: 5, count: 32_000)))
        }
        queue.finish()
        var received = 0
        do {
            for try await _ in queue.stream { received += 1 }
            Issue.record("Overflow must be explicit.")
        } catch { #expect(error is ClipFailure) }
        #expect(received == 8)
    }
}
