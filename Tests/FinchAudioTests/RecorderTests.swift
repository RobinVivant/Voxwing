import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import FinchAudio

struct RecorderTests {
    @Test func alignsTracksAndRemovesPauseButKeepsMutedTime() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide)
        fixture.send(mic: 0.25, system: 0.5)
        await recorder.setPaused(true)
        fixture.send(mic: 1, system: 1)
        fixture.advance(2)
        await recorder.tick()
        await recorder.setPaused(false)
        fixture.send(mic: -0.25, system: -0.5)
        await recorder.setMicrophoneMuted(true)
        fixture.send(mic: 1, system: 0.125)
        await recorder.tick()
        await recorder.setMicrophoneMuted(false)
        fixture.send(mic: 0.125, system: -0.125)
        async let first = recorder.stop()
        async let second = recorder.stop()
        let (a, b) = await (first, second)
        #expect(a == b)
        #expect(a.warnings.isEmpty)
        #expect(a.duration == 0.4)
        #expect(a.files.count == 2)
        try checkTrack(try #require(a.files[.microphone]), values: [0.25, -0.25, 0, 0.125])
        try checkTrack(try #require(a.files[.system]), values: [0.5, -0.5, 0.125, -0.125])
        var levels: [Double] = []
        for await event in recorder.events {
            if case .levels(let elapsed, let mic, let remote) = event {
                levels.append(elapsed)
                #expect((0...1).contains(mic))
                #expect((0...1).contains(remote))
            }
        }
        #expect(levels.contains(0.1))
        #expect(levels.contains(0.3))
    }

    @Test func micAndSystemCanEachRunAlone() async throws {
        for source in AudioSource.allCases {
            let fixture = RecordingFixture()
            defer { fixture.cleanUp() }
            fixture.microphonePermission.store(source == .microphone, ordering: .relaxed)
            let recorder = fixture.recorder()
            try await recorder.start(folder: fixture.folder, target: source == .microphone ? .none : .systemWide,
                                     microphone: source == .microphone)
            fixture.send(mic: 0.25, system: 0.5)
            let result = await recorder.stop()
            #expect(result.files.keys.sorted { $0.rawValue < $1.rawValue } == [source])
            #expect(fixture.microphone.didStart == (source == .microphone))
            #expect(fixture.system.didStart == (source == .system))
        }
    }

    @Test func rollsBackOnPartialStartup() async {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        fixture.system.disconnected.store(true, ordering: .relaxed)
        let recorder = fixture.recorder()
        await #expect(throws: (any Error).self) {
            try await recorder.start(folder: fixture.folder, target: .systemWide)
        }
        #expect(fixture.microphone.didStop)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: fixture.folder.path)) == [])
        #expect(await recorder.stop().files.isEmpty)
    }

    @Test func interruptPreservesAudioAndReportsFailure() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide)
        for _ in 0..<12 { fixture.send(mic: 0.3, system: 0.1) }
        fixture.system.disconnected.store(true, ordering: .relaxed)
        await recorder.tick()
        #expect(fixture.microphone.didStop)
        let result = await recorder.stop()
        #expect(result.files.count == 2)
        #expect(result.duration == 1.2)
        var failed = false
        for await event in recorder.events {
            if case .failed(let reason) = event {
                failed = true
                #expect(result.warnings.contains(reason))
            }
        }
        #expect(failed)
    }

    @Test func lowDiskAndDeniedPermissionDoNotOpenHardware() async {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        fixture.space.store(10, ordering: .relaxed)
        let lowDisk = fixture.recorder()
        await #expect(throws: (any Error).self) {
            try await lowDisk.start(folder: fixture.folder, target: .systemWide)
        }
        fixture.space.store(.max, ordering: .relaxed)
        fixture.microphonePermission.store(false, ordering: .relaxed)
        let denied = fixture.recorder()
        await #expect(throws: (any Error).self) {
            try await denied.start(folder: fixture.folder, target: .systemWide)
        }
        #expect(!fixture.microphone.didStart)
        #expect(!fixture.system.didStart)
    }

    @Test func deviceSilenceIsVisibleAtStop() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide)
        for _ in 0..<20 { fixture.send(mic: 0, system: 0) }
        let output = await recorder.stop()
        #expect(output.warnings.contains { $0.contains("microphone") })
        #expect(output.warnings.contains { $0.contains("Screen & System Audio Recording") })
    }

    @Test func reportsLossOfSignalAfterAWorkingStart() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide)
        fixture.send(mic: 0.3, system: 0.5)
        for _ in 0..<32 {
            for _ in 0..<10 { fixture.send(mic: 0.3, system: 0) }
            await recorder.tick()
        }
        let output = await recorder.stop()
        #expect(output.warnings.contains { $0.contains("system") && $0.contains("silence") })
        #expect(!output.warnings.contains { $0.contains("microphone") })
        #expect(output.files.count == 2)
    }

    @Test func lowDiskInterruptsAndPreservesCurrentFiles() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide)
        for _ in 0..<15 { fixture.send(mic: 0.2, system: 0.5) }
        fixture.space.store(50_000_000, ordering: .relaxed)
        await recorder.tick()
        let output = await recorder.stop()
        #expect(output.warnings.contains { $0.contains("disk space") })
        #expect(output.files.count == 2)
        #expect(output.duration == 1.5)
        #expect(fixture.microphone.didStop && fixture.system.didStop)
    }

    @Test func hungSourceCannotSilentlyContinue() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide)
        fixture.send(mic: 0.5, system: 0.3)
        fixture.advance(5.5)
        await recorder.tick()
        #expect(fixture.microphone.didStop && fixture.system.didStop)
        let result = await recorder.stop()
        #expect(result.warnings.contains { $0.contains("stopped delivering audio") })
    }

    @Test func stoppingDuringPermissionRequestNeverOpensHardware() async {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let (waiting, notify) = AsyncStream<Void>.makeStream()
        let (decision, signal) = AsyncStream<Bool>.makeStream()
        let recorder = MeetingRecorder(environment: RecorderEnvironment(
            makeDevice: { _, _ in fixture.microphone },
            requestMicrophone: {
                notify.finish()
                for await allowed in decision { return allowed }
                return false
            },
            availableSpace: { _ in .max }
        ))
        let action = Task { try await recorder.start(folder: fixture.folder, target: .none) }
        for await _ in waiting {}
        let result = await recorder.stop()
        signal.yield(true)
        signal.finish()
        await #expect(throws: CancellationError.self) { try await action.value }
        #expect(!fixture.microphone.didStart)
        #expect(result.files.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FINCHAUDIO_TEST_LONG"] == "1"))
    func tenMinutesStaySampleAlignedThroughFivePauses() async throws {
        let fixture = RecordingFixture()
        defer { fixture.cleanUp() }
        let recorder = fixture.recorder()
        try await recorder.start(folder: fixture.folder, target: .systemWide)
        for second in 0..<600 {
            if second % 120 == 60 {
                await recorder.setPaused(true)
                fixture.advance(60)
                await recorder.setPaused(false)
            }
            await recorder.setMicrophoneMuted(second % 5 == 3)
            for _ in 0..<10 { fixture.send(mic: 0.3, system: 0.5) }
            await recorder.tick()
            // The simulation skips a second of real device wait on every tick.
            // Give concurrent socket and cancellation tests a turn on small runners.
            await Task.yield()
        }
        let result = await recorder.stop()
        #expect(result.warnings.isEmpty)
        #expect(result.duration == 600)
        for source in AudioSource.allCases {
            let file = try AVAudioFile(forReading: #require(result.files[source]))
            #expect(file.length == 9_600_000)
            let frame = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 320))
            for second in [59, 60, 539, 540, 598, 599] {
                file.framePosition = Int64(second * 16_000 + 8_000 - 160)
                try file.read(into: frame)
                let expected: Float = source == .system ? 0.5 : (second % 5 == 3 ? 0 : 0.3)
                let samples = try #require(frame.floatChannelData?[0])
                let sample = samples[160]
                #expect(abs(sample - expected) < 0.001,
                        "\(source) at \(second).5 s expected \(expected), got \(sample) with neighbors \(samples[50]) and \(samples[270])")
            }
        }
    }

    private func checkTrack(_ url: URL, values: [Float]) throws {
        let audio = try AVAudioFile(forReading: url)
        let expected = 1_600 * values.count
        try #require(audio.length == expected)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: UInt32(expected)))
        try audio.read(into: buffer)
        let pcm = try #require(buffer.floatChannelData?[0])
        for (index, value) in values.enumerated() {
            #expect(abs(pcm[index * 1_600 + 800] - value) < 0.001)
        }
    }
}

final class SyntheticDevice: CaptureDevice, Sendable {
    let ring = AudioPacketRing(maximumFrames: 8192)
    let started = Atomic(false)
    let stopped = Atomic(false)
    var didStart: Bool { started.load(ordering: .relaxed) }
    var didStop: Bool { stopped.load(ordering: .relaxed) }
    let disconnected = Atomic(false)
    let rate: Double
    init(rate: Double) { self.rate = rate }
    func start() throws -> Double {
        try checkHealth()
        started.store(true, ordering: .relaxed)
        return rate
    }
    func checkHealth() throws {
        if disconnected.load(ordering: .relaxed) { throw CocoaError(.fileReadNoSuchFile) }
    }
    func stop() -> [String] {
        stopped.store(true, ordering: .relaxed)
        return []
    }
}

final class RecordingFixture: Sendable {
    let microphone = SyntheticDevice(rate: 16_000)
    let system = SyntheticDevice(rate: 48_000)
    let microphonePermission = Atomic(true)
    let space = Atomic<Int64>(.max)
    let time = Atomic<UInt64>(AVAudioTime.hostTime(forSeconds: 100))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func recorder() -> MeetingRecorder {
        MeetingRecorder(environment: RecorderEnvironment(
            makeDevice: { [self] source, _ in source == .microphone ? microphone : system },
            requestMicrophone: { [self] in microphonePermission.load(ordering: .relaxed) },
            now: { [self] in time.load(ordering: .relaxed) },
            availableSpace: { [self] _ in space.load(ordering: .relaxed) },
            pollInterval: .seconds(3600)
        ))
    }

    func advance(_ seconds: Double) {
        time.wrappingAdd(AVAudioTime.hostTime(forSeconds: seconds), ordering: .relaxed)
    }

    func send(mic: Float, system remote: Float) {
        let now = time.load(ordering: .relaxed)
        microphone.ring.submit([Float](repeating: mic, count: 1600), at: now)
        system.ring.submit([Float](repeating: remote, count: 4800), at: now)
        advance(0.1)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }
}
