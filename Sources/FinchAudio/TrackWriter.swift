import AVFoundation
import Foundation

enum TrackError: LocalizedError {
    case unsupportedFormat, invalidTime, conversionFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "This audio format is unavailable. Check your audio device and try again."
        case .invalidTime: "The recording clock was interrupted. The audio recorded so far has been saved."
        case .conversionFailed: "The recorder could not convert audio from this device."
        }
    }
}

/// Actor-confined. Converted samples are buffered in 100 ms blocks shared by the disk
/// writer and speech analyzer, so each timestamp refers to exactly the audio on disk.
final class TrackWriter {
    static let rate = 16_000
    private static let blockSize: AVAudioFrameCount = 1_600
    let url: URL
    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private var block: AVAudioPCMBuffer
    private(set) var frames: Int64 = 0
    private(set) var peak: Float = 0
    private(set) var lastSignalFrame: Int64?
    var hasSignal: Bool { lastSignalFrame != nil }
    var onBlock: ((AVAudioPCMBuffer, Int64) -> Void)?

    init(url: URL, inputRate: Double) throws {
        guard inputRate.isFinite, (8_000...384_000).contains(inputRate),
              let input = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1),
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Self.rate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output),
              let block = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: Self.blockSize)
        else { throw TrackError.unsupportedFormat }
        self.converter = converter
        converter.primeMethod = .none
        self.block = block
        self.url = url
        // Reserve the path first, so an existing recording can never be truncated.
        try Data().write(to: url, options: .withoutOverwriting)
        do {
            file = try AVAudioFile(forWriting: url, settings: output.settings,
                                   commonFormat: .pcmFormatInt16, interleaved: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func append(_ samples: UnsafeBufferPointer<Float>, atFrame start: Int64) throws {
        guard let data = samples.baseAddress, !samples.isEmpty else { return }
        let delta = start - frames
        // Ignore sub-millisecond rounding and the small, constant converter delay.
        // Larger gaps (including lost buffers) get silence, preserving the other track's clock.
        let tolerance: Int64 = 48
        if delta > tolerance {
            converter.reset()
            try pad(to: start)
        }
        guard let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: UInt32(samples.count)),
              let inputData = input.floatChannelData?[0] else { throw TrackError.conversionFailed }
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = UInt32(ceil(Double(samples.count) * ratio)) + 256
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
        else { throw TrackError.conversionFailed }
        var error: NSError?
        var supplied = 0
        let status = converter.convert(to: output, error: &error) { requested, flag in
            // The converter may ask for only part of a hardware packet. Returning
            // the whole buffer can cause it to discard the remaining samples.
            let count = min(Int(requested), samples.count - supplied)
            guard count > 0 else {
                flag.pointee = .noDataNow
                return nil
            }
            input.frameLength = UInt32(count)
            inputData.update(from: data.advanced(by: supplied), count: count)
            supplied += count
            flag.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error, supplied == samples.count, let pcm = output.int16ChannelData?[0]
        else { throw TrackError.conversionFailed }
        let skip = delta < -tolerance ? min(Int(-delta), Int(output.frameLength)) : 0
        let count = Int(output.frameLength) - skip
        var packetPeak: Float = 0
        for frame in skip..<Int(output.frameLength) {
            packetPeak = max(packetPeak, abs(Float(pcm[frame])) / 32_768)
        }
        peak = max(peak, packetPeak)
        try write(pcm.advanced(by: skip), count: count)
        if packetPeak > 0 { lastSignalFrame = frames }
    }

    func pad(to end: Int64) throws {
        guard end > frames else { return }
        guard end - frames <= 10 * Self.rate else { throw TrackError.invalidTime }
        try write(nil, count: Int(end - frames))
    }

    func resetConversion() {
        converter.reset()
        peak = 0
    }

    func takePeak() -> Float {
        defer { peak = 0 }
        return peak
    }

    func close() throws {
        defer { file.close() }
        try flush()
    }

    private func write(_ source: UnsafePointer<Int16>?, count: Int) throws {
        var copied = 0
        while copied < count {
            let n = min(count - copied, Int(block.frameCapacity - block.frameLength))
            guard let pcm = block.int16ChannelData?[0] else { throw TrackError.conversionFailed }
            let destination = pcm.advanced(by: Int(block.frameLength))
            if let source {
                destination.update(from: source.advanced(by: copied), count: n)
            } else {
                destination.update(repeating: 0, count: n)
            }
            block.frameLength += UInt32(n)
            frames += Int64(n)
            copied += n
            if block.frameLength == block.frameCapacity { try flush() }
        }
    }

    private func flush() throws {
        guard block.frameLength > 0 else { return }
        guard let next = AVAudioPCMBuffer(pcmFormat: block.format, frameCapacity: Self.blockSize)
        else { throw TrackError.conversionFailed }
        try file.write(from: block)
        onBlock?(block, frames - Int64(block.frameLength))
        block = next
    }
}
