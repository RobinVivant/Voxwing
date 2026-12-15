import AppKit
import CryptoKit
import FinchEngine
import Foundation
import Testing
@testable import Voxwing

struct PrivacyTests {
    @Test func aPowerOrSessionWakeCannotClearAScreenLock() {
        var gate = SessionGate()
        gate.receive(.init("com.apple.screenIsLocked"))
        gate.receive(NSWorkspace.willSleepNotification)
        gate.receive(NSWorkspace.sessionDidResignActiveNotification)
        gate.receive(NSWorkspace.didWakeNotification)
        #expect(gate.screenLock && gate.signedOutOfConsole && !gate.sleeping)
        gate.receive(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(gate.screenLock && gate.blocked)
        gate.receive(.init("com.apple.screenIsUnlocked"))
        #expect(!gate.screenLock)
        #expect(!SessionGate.canUseConsole(nil))
        #expect(!SessionGate.canUseConsole(["kCGSSessionOnConsoleKey": true]))
        let ready = ["kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true]
        #expect(SessionGate.canUseConsole(ready))
        #expect(!SessionGate.canUseConsole(ready.merging(["CGSSessionScreenIsLocked": true]) { _, b in b }))
    }

    @Test func settingsAreAuthenticatedAndGlobalAgentAccessIsPerLaunch() throws {
        let home = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let vault = try NotebookVault(directory: home, key: SymmetricKey(size: .bits256))
        var options = Preferences()
        options.phrases = "Synthetic secret phrase"
        options.agentAccess = true
        options.writer = .localCompatible
        options.endpoint.model = "local-id"
        options.endpoint.speech = SpeechAPI(model: "my-speech-api", output: .timed)
        try options.save(to: vault)
        let disk = try Data(contentsOf: home.appending(path: "Settings.v1"))
        #expect(disk.range(of: Data(options.phrases.utf8)) == nil)
        let restored = try Preferences.read(from: vault)
        #expect(!restored.agentAccess)
        #expect(restored.phrases == options.phrases)
        #expect(restored.endpoint.model == "local-id")
        #expect(restored.endpoint.speech == options.endpoint.speech)
        let wrong = try NotebookVault(directory: home, key: SymmetricKey(size: .bits256))
        #expect(throws: (any Error).self) { try Preferences.read(from: wrong) }
    }

    @MainActor @Test func revocationStopsAccessEvenIfTheDiskRejectsTheWrite() throws {
        let app = Workspace(demo: true)
        app.bootstrap()
        defer { app.shutdown() }
        let vault = try #require(app.vault)
        let note = try #require(app.selected)
        app.preferences.agentAccess = true
        app.setPrivacy(note.id, local: false, share: true)
        #expect(try vault.load().meetings.first?.shareWithAgents == true)
        let document = vault.document(note.id)
        let backup = document.deletingLastPathComponent().appending(path: "original")
        try FileManager.default.moveItem(at: document, to: backup)
        try FileManager.default.createDirectory(at: document, withIntermediateDirectories: false)
        app.setPrivacy(note.id, local: true, share: false)
        #expect(!app.preferences.agentAccess)
        #expect(app.selected?.localOnly == true && app.selected?.shareWithAgents == false)
        #expect(app.failedRevocations.contains(note.id))
        #expect(app.notice?.message.contains("privacy change") == true)
        try FileManager.default.removeItem(at: document)
        try FileManager.default.moveItem(at: backup, to: document)
        #expect(app.persist(note.id))
        #expect(app.failedRevocations.isEmpty)
        #expect(try vault.load().meetings.first?.localOnly == true)
    }
}
