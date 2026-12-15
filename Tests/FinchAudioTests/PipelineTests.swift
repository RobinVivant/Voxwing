import AVFoundation
import Foundation
import Testing
@testable import FinchAudio

struct PipelineTests {
    @Test func gateSuppressesUnwantedAudioAndKeepsBoundedBacklog() {
        let ring = AudioPacketRing(capacity: 2)
        ring.submit([1, 1], at: 100)
        ring.enable(from: 200)
        ring.submit([1, 1], at: 199)
        ring.submit([0.75, 0.25, 1, -1], channels: 2, at: 200)
        ring.submit([-0.5], at: 300)
        ring.submit([0.1], at: 400)
        ring.suspend()
        ring.submit([1, 1], at: 500)
        var timestamps: [UInt64] = []
        var samples: [Float] = []
        ring.drain { buffer, time in
            timestamps.append(time)
            samples.append(contentsOf: buffer)
        }
        #expect(timestamps == [200, 300])
        #expect(samples == [0.5, 0, -0.5])
        #expect(ring.didOverflow)
        ring.enable(from: 600)
        ring.submit([1], at: 600)
        ring.drain { buffer, time in
            #expect(buffer.count == 1)
            #expect(time == 600)
        }
    }

    @Test func resamplesAndPadsInRealCAF() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TrackWriter(url: url, inputRate: 48_000)
        for offset in 0..<50 {
            let samples = [Float](repeating: 0.5, count: 480)
            try samples.withUnsafeBufferPointer {
                try writer.append($0, atFrame: 4_000 + Int64(offset * 160))
            }
        }
        try writer.pad(to: 16_000)
        try writer.close()
        let audio = try AVAudioFile(forReading: url)
        #expect(audio.length == 16_000)
        #expect(audio.fileFormat.sampleRate == 16_000)
        #expect(audio.fileFormat.channelCount == 1)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_000))
        try audio.read(into: buffer)
        let samples = try #require(buffer.floatChannelData?[0])
        #expect(abs(samples[2_000]) < 0.0001)
        #expect(abs(samples[8_000] - 0.5) < 0.003)
        #expect(abs(samples[14_000]) < 0.0001)
        #expect(throws: (any Error).self) { try TrackWriter(url: url, inputRate: 48_000) }
        #expect(try AVAudioFile(forReading: url).length == 16_000)
    }

    @Test(arguments: [8_000, 16_000, 24_000, 44_100, 48_000, 96_000])
    func handlesShortHardwarePacketsAtCommonRates(rate: Int) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TrackWriter(url: url, inputRate: Double(rate))
        for offset in stride(from: 0, to: rate, by: 128) {
            let samples = [Float](repeating: 0.3, count: min(128, rate - offset))
            let frame = Int64((Double(offset) * 16_000 / Double(rate)).rounded())
            try samples.withUnsafeBufferPointer { try writer.append($0, atFrame: frame) }
        }
        try writer.pad(to: 16_000)
        try writer.close()
        let audio = try AVAudioFile(forReading: url)
        #expect(abs(audio.length - 16_000) <= 1)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_000))
        try audio.read(into: buffer)
        let pcm = try #require(buffer.floatChannelData?[0])
        let stable = UnsafeBufferPointer(start: pcm.advanced(by: 100), count: 15_800)
        #expect(stable.allSatisfy { abs($0 - 0.3) < 0.003 })
    }

    @Test func aLargePacketDoesNotLoseSamplesWhenTheConverterRequestsSmallerSlices() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TrackWriter(url: url, inputRate: 48_000)
        // A repeated first slice has the right length but the wrong waveform.
        let levels: [Float] = [0.125, -0.5, 0.75, -0.25, 0.375]
        let samples = levels.flatMap { [Float](repeating: $0, count: 960) }
        try samples.withUnsafeBufferPointer { try writer.append($0, atFrame: 0) }
        try writer.close()
        let output = try AVAudioFile(forReading: url)
        #expect(output.length == 1_600)
        let block = try #require(AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 1_600))
        try output.read(into: block)
        try #require(block.frameLength == 1_600)
        let pcm = try #require(block.floatChannelData?[0])
        for (index, level) in levels.enumerated() {
            #expect(abs(pcm[index * 320 + 160] - level) < 0.003)
        }
    }
}

extension AudioPacketRing {
    func submit(_ samples: [Float], channels: UInt32 = 1, at time: UInt64) {
        samples.withUnsafeBufferPointer { source in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: channels, mDataByteSize: UInt32(source.count * MemoryLayout<Float>.stride),
                mData: UnsafeMutableRawPointer(mutating: source.baseAddress)
            ))
            push(&list, hostTime: time)
        }
    }
}
