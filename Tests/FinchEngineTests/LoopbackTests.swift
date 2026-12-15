import AVFoundation
import CryptoKit
import FinchEngine
import Foundation
import Testing

/// The fixture binds a random port on IPv4 loopback only. These requests go
/// through the same URLSession and media conversion used by the desktop app.
struct LoopbackTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOXWING_LOOPBACK_TEST"] == "1"))
    func localAudioToEncryptedRecap() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let vault = try NotebookVault(directory: root, key: SymmetricKey(size: .bits256))
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "scripts/loopback-fixture.py")
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = ["-I", "-u", fixture.path]
        process.standardOutput = pipe
        process.currentDirectoryURL = root
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let data = pipe.fileHandleForReading.availableData
        let port = try #require(UInt16(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        let server = "http://localhost:\(port)"
        var original = Meeting(title: "Private event", origin: .imported)
        original.notes = "Do not disclose"
        original.localOnly = true
        original.tracks = [.imported]
        try vault.save(original)
        let track = vault.audio(.imported, for: original.id)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: track, settings: format.settings)
        let block = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000))
        block.frameLength = 32_000
        let samples = try #require(block.floatChannelData?[0])
        for frame in 0..<32_000 { samples[frame] = sin(Float(frame) * 0.1) / 2 }
        try file.write(from: block)
        file.close()

        let compatible = ModelConfiguration(provider: .localCompatible, model: "review", baseURL: server + "/v1",
                                            timeout: 10, speech: .init(model: "speech", output: .speakers))
        let ollama = ModelConfiguration(provider: .ollama, model: "voice", baseURL: server, timeout: 10)
        for config in [compatible, ollama] {
            let client = ModelClient(configuration: config)
            let catalog = try await client.models()
            #expect(catalog.contains { $0.id == (config.provider == .ollama ? "voice:latest" : "review") })
            let engine = NotebookIntelligence(config: config)
            let transcript = try await engine.transcribe(original, vault: vault)
            var note = transcript.applying(to: original)
            try #require(note.speakers.count == 2 && note.utterances.count == 2)
            #expect(note.utterances.last?.text == "I can do Friday.")
            let result = try await engine.summarize(note, options: RecapOptions(mode: .device))
            note.replaceRecap(result)
            let task = try #require(note.recap.items.first)
            #expect(task.owner == note.speakers.last?.id)
            #expect(task.citation == note.utterances.last?.id)
            try vault.save(note)
            #expect(try vault.load().meetings.first?.recap == result)
        }
    }
}
