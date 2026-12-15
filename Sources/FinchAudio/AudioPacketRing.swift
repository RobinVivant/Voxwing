import CoreAudio
import Synchronization

/// One HAL callback produces and the recorder actor consumes. A slot belongs to the
/// producer until its index is published, then to the consumer until it is released.
/// The real-time callback never allocates, waits on a lock, or touches the file system.
final class AudioPacketRing: @unchecked Sendable {
    private struct Header {
        var hostTime: UInt64 = 0
        var frames: Int = 0
    }

    private let capacity: Int
    private let maximumFrames: Int
    private let headers: UnsafeMutablePointer<Header>
    private let samples: UnsafeMutablePointer<Float>
    private let head = Atomic<Int>(0)
    private let tail = Atomic<Int>(0)
    private let gate = Atomic<UInt64>(.max)
    private let overflow = Atomic<Bool>(false)
    private let invalidBuffer = Atomic<Bool>(false)

    init(capacity: Int = 256, maximumFrames: Int = 4096) {
        self.capacity = capacity
        self.maximumFrames = maximumFrames
        headers = .allocate(capacity: capacity)
        headers.initialize(repeating: Header(), count: capacity)
        samples = .allocate(capacity: capacity * maximumFrames)
        samples.initialize(repeating: 0, count: capacity * maximumFrames)
    }

    deinit {
        headers.deinitialize(count: capacity)
        headers.deallocate()
        samples.deinitialize(count: capacity * maximumFrames)
        samples.deallocate()
    }

    var didOverflow: Bool { overflow.exchange(false, ordering: .acquiringAndReleasing) }
    var receivedInvalidBuffer: Bool { invalidBuffer.load(ordering: .acquiring) }

    func enable(from hostTime: UInt64) { gate.store(hostTime, ordering: .releasing) }
    func suspend() { gate.store(.max, ordering: .releasing) }

    func push(_ input: UnsafePointer<AudioBufferList>, hostTime: UInt64) {
        let enabledFrom = gate.load(ordering: .acquiring)
        guard enabledFrom != .max, hostTime >= enabledFrom else { return }
        let index = head.load(ordering: .relaxed)
        guard index - tail.load(ordering: .acquiring) < capacity else {
            overflow.store(true, ordering: .releasing)
            return
        }
        let slot = index % capacity
        let destination = samples.advanced(by: slot * maximumFrames)
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var totalChannels = 0
        var frames = 0
        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            let channels = Int(buffer.mNumberChannels)
            let byteCount = Int(buffer.mDataByteSize)
            guard channels > 0, byteCount.isMultiple(of: channels * MemoryLayout<Float>.stride) else {
                invalidBuffer.store(true, ordering: .releasing)
                return
            }
            let count = byteCount / channels / MemoryLayout<Float>.stride
            guard count <= maximumFrames, frames == 0 || count == frames else {
                invalidBuffer.store(true, ordering: .releasing)
                return
            }
            let source = data.assumingMemoryBound(to: Float.self)
            frames = count
            if channels == 1 && totalChannels == 0 {
                destination.update(from: source, count: frames)
            } else {
                for frame in 0..<frames {
                    var sum = totalChannels > 0 ? destination[frame] : 0
                    for channel in 0..<channels { sum += source[frame * channels + channel] }
                    destination[frame] = sum
                }
            }
            totalChannels += channels
        }
        guard totalChannels > 0, gate.load(ordering: .acquiring) == enabledFrom else { return }
        if totalChannels > 1 {
            let scale = 1 / Float(totalChannels)
            for frame in 0..<frames { destination[frame] *= scale }
        }
        headers[slot] = Header(hostTime: hostTime, frames: frames)
        head.store(index + 1, ordering: .releasing)
    }

    func drain(_ consume: (UnsafeBufferPointer<Float>, UInt64) throws -> Void) rethrows {
        let end = head.load(ordering: .acquiring)
        for index in tail.load(ordering: .relaxed)..<end {
            defer { tail.store(index + 1, ordering: .releasing) }
            let slot = index % capacity
            let header = headers[slot]
            let source = samples.advanced(by: slot * maximumFrames)
            try consume(UnsafeBufferPointer(start: source, count: header.frames), header.hostTime)
        }
    }
}
