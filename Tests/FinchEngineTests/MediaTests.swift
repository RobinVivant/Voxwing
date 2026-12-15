import AVFoundation
import Foundation
import Testing
@testable import FinchEngine

@Suite struct MediaTests {
    @Test func importNormalizesAndChunkingPreservesDuration() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try NotebookVault.makePrivate(home)
        defer { try? FileManager.default.removeItem(at: home) }
        let input = home.appending(path: "source.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let file = try AVAudioFile(forWriting: input, settings: format.settings)
        let signal = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 110_250))
        signal.frameLength = signal.frameCapacity
        for i in 0..<Int(signal.frameLength) {
            for channel in 0..<2 { signal.floatChannelData?[channel][i] = sin(Float(i) * 0.1) * 0.4 }
        }
        try file.write(from: signal)
        file.close()

        let normalized = home.appending(path: "imported.caf")
        let seconds = try await AudioFiles.normalize(input, to: normalized)
        #expect(abs(seconds - 2.5) < 0.01)
        let audio = try AVAudioFile(forReading: normalized)
        #expect(audio.fileFormat.sampleRate == 16_000)
        #expect(audio.fileFormat.channelCount == 1)
        let clip = home.appending(path: "clip.wav")
        try AudioFiles.mix([normalized, normalized], start: 2, duration: 1, to: clip)
        let part = try AVAudioFile(forReading: clip)
        #expect(abs(Double(part.length) / 16_000 - 0.5) < 0.01)
        let samples = try #require(AVAudioPCMBuffer(pcmFormat: part.processingFormat, frameCapacity: 5_000))
        try part.read(into: samples)
        let values = try #require(samples.floatChannelData?[0])
        #expect((0..<4_000).contains { abs(values[$0]) > 0.2 })
        let chunks = AudioFiles.ranges(duration: 1_209.25, maximum: 600)
        #expect(chunks == [0..<600, 600..<1200, 1200..<1209.25])
        #expect(AudioFiles.ranges(duration: 0).isEmpty)
    }
}
