import CryptoKit
import FinchEngine
import Foundation
import Testing

/// Opt in with VOXWING_CODEX_SMOKE=1. Sends a synthetic voice clip and its
/// transcript through the signed-in Codex CLI. Uses the account's quota.
struct CodexSmokeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOXWING_CODEX_SMOKE"] == "1"))
    func syntheticAudioToCitedRecap() async throws {
        let config = ModelConfiguration(provider: .codex, model: "gpt-6.3-astra")
        let models = try await ModelClient(configuration: config).models()
        try #require(models.contains { $0.id == config.model && $0.supportsAudio == true })

        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let vault = try NotebookVault(directory: folder, key: SymmetricKey(size: .bits256))
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appending(path: "fixture.wav")
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = [
            "-v", "Samantha", "-o", audio.path, "--file-format=WAVE", "--data-format=LEI16@16000",
            "We agreed to launch the new calendar on Friday. I will prepare the invitations by Thursday.",
        ]
        try say.run()
        say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        var meeting = Meeting(title: "Calendar trial", origin: .imported)
        meeting.tracks = [.imported]
        try vault.save(meeting)
        let track = vault.audio(.imported, for: meeting.id)
        meeting.duration = try await AudioFiles.normalize(audio, to: track)

        let engine = NotebookIntelligence(config: config)
        let draft = try await engine.transcribe(meeting, vault: vault)
        meeting = draft.applying(to: meeting)
        try #require(meeting.export(.text).localizedStandardContains("calendar"))
        let recap = try await engine.summarize(meeting, options: .init(mode: .audio), audio: [track])
        meeting.replaceRecap(recap)
        try #require(meeting.summaryText.localizedStandardContains("Friday"))
        try #require(recap.items.contains { $0.kind == .action && meeting.citation($0) != nil })
        let answer = try await engine.ask("Which day was chosen for the launch?", about: [meeting], mode: .transcript)
        #expect(answer.localizedStandardContains("Friday"))
        try vault.save(meeting)
        #expect(try vault.load().meetings.first?.recap == recap)
    }
}
