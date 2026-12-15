import Darwin
import Foundation
import Testing
@testable import VoxwingKit

// Clients are separate processes in production. In these tests the server needs
// Swift's cooperative pool to answer them, so blocking reads must run elsewhere.
private func runBlockingClient<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            continuation.resume(with: Result(catching: operation))
        }
    }
}

struct AgentBridgeTests {
    @MainActor private final class Library {
        var meetings: [Meeting] = []
    }

    private func fixture(_ title: String = "Published") -> Meeting {
        var entry = Meeting(title: title, origin: .sample)
        entry.shareWithAgents = true
        let speaker = entry.addSpeaker(name: "Lee")
        let quote = Utterance(speaker: speaker, start: 5, end: 9, text: "Réunion demain.", track: .system)
        entry.utterances = [
            quote,
            Utterance(speaker: speaker, start: 11, end: 14, text: "Second line", track: .microphone),
        ]
        entry.notes = "Draft text"
        entry.invitees = ["undisclosed email"]
        entry.warnings = ["undisclosed warning"]
        entry.speakers[0].suggestedName = "undisclosed identity"
        entry.recap = Recap(overview: "[[p1]] agreed.", items: [
            RecapItem(kind: .decision, body: "Proceed", citation: quote.id),
            RecapItem(kind: .action, body: "Send letter", owner: speaker, citation: quote.id, due: "Friday"),
            RecapItem(kind: .action, body: "Finished work", done: true),
        ])
        return entry
    }

    private func text(_ request: AgentQuery, _ meetings: [Meeting]) throws -> String {
        String(decoding: try AgentDataset.evaluate(request, meetings: meetings), as: UTF8.self)
    }

    @Test func everyReadRequiresReadyExplicitNonprivateOptIn() throws {
        let visible = fixture()
        var privateNote = fixture("Local secret")
        privateNote.localOnly = true
        var live = fixture("Live secret")
        live.state = .recording
        var hidden = fixture("Hidden secret")
        hidden.shareWithAgents = false
        let entries = [privateNote, live, hidden, visible]
        for request in [AgentQuery(.list), AgentQuery(.search, query: "reun"), AgentQuery(.followUps)] {
            let result = try text(request, entries)
            #expect(result.contains("Published"))
            #expect(!result.contains("secret"))
            #expect(!result.contains("undisclosed"))
        }
        for id in [privateNote.id, live.id, hidden.id, UUID()] {
            #expect(throws: AgentFailure.notFound) { try text(AgentQuery(.get, id: id), entries) }
        }
        let tasks = try text(AgentQuery(.followUps), entries)
        #expect(tasks.contains("Send letter"))
        #expect(!tasks.contains("Finished work"))
    }

    @Test func detailsExposeOnlyRequestedTextAndCorrectPage() throws {
        let meeting = fixture()
        let overview = try text(AgentQuery(.get, id: meeting.id), [meeting])
        #expect(overview.contains("Lee agreed."))
        #expect(overview.contains("Proceed"))
        #expect(!overview.contains("Réunion"))
        #expect(!overview.contains("Draft text"))
        #expect(!overview.contains("undisclosed"))
        let second = try text(
            AgentQuery(.get, id: meeting.id, offset: 1, limit: 1, transcript: true, notes: true), [meeting])
        #expect(second.contains("Draft text"))
        #expect(second.contains("Second line"))
        #expect(!second.contains("Réunion"))
        #expect(!second.contains("undisclosed"))
    }

    @Test func rejectsUnboundedAndIncompatibleRequests() {
        for request in [
            AgentQuery(.get), AgentQuery(.list, offset: -1), AgentQuery(.list, limit: 0),
            AgentQuery(.list, limit: Int.max), AgentQuery(.list, offset: Int.max),
            AgentQuery(.search, query: ""), AgentQuery(.search, query: String(repeating: "a", count: 1000)),
            AgentQuery(.list, transcript: true),
        ] {
            #expect(throws: AgentFailure.invalid) { try text(request, [fixture()]) }
        }
    }

    @Test func searchAndProjectionExcludeAppTagsAndBookmarks() throws {
        var meeting = fixture()
        meeting.tags = ["exclusivecategory"]
        meeting.appName = "privatesource"
        meeting.bookmarks = [.init(time: 1, text: "hiddenbookmark")]
        for token in ["exclusivecategory", "privatesource", "hiddenbookmark"] {
            let result = try text(AgentQuery(.search, query: token), [meeting])
            #expect(!result.contains(meeting.title))
            #expect(try !text(AgentQuery(.get, id: meeting.id), [meeting]).contains(token))
        }
    }

    private var directory: URL {
        URL(filePath: "/tmp/vw-agent-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @MainActor
    @Test func socketChecksAccessOnEveryRequestAndImmediatelyStops() async throws {
        let root = directory
        let server = AgentBridgeServer(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        let client = AgentClient(directory: root)
        let meeting = fixture()
        let library = Library()
        library.meetings = [meeting]
        try server.start { library.meetings }
        #expect(server.isRunning)
        let path = root.appending(path: "agent.sock").path
        let directoryMode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
        let socketMode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        #expect(directoryMode?.intValue == 0o700)
        #expect(socketMode?.intValue == 0o600)
        let request = AgentQuery(.get, id: meeting.id)
        let result = try await runBlockingClient { try client.call(request) }
        #expect(String(decoding: result, as: UTF8.self).contains("Published"))
        library.meetings = []
        await #expect(throws: AgentFailure.notFound) {
            try await runBlockingClient { try client.call(request) }
        }
        server.stop()
        #expect(!server.isRunning)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(throws: AgentFailure.unavailable) { try client.call(request) }
    }

    @MainActor
    @Test func revocationDuringReadWithholdsPreparedResult() async throws {
        let root = directory
        let server = AgentBridgeServer(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        let client = AgentClient(directory: root)
        let meeting = fixture()
        var calls = 0
        try server.start {
            calls += 1
            return calls == 1 ? [meeting] : []
        }
        await #expect(throws: AgentFailure.changed) {
            try await runBlockingClient { try client.call(AgentQuery(.list)) }
        }
    }

    @MainActor
    @Test func socketPathNeverReplacesRegularFilesOrRunningServers() throws {
        let root = directory
        let server = AgentBridgeServer(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        let other = AgentBridgeServer(directory: root)
        try server.start { [] }
        #expect(throws: AgentFailure.alreadyRunning) { try other.start { [] } }
        server.stop()
        let path = root.appending(path: "agent.sock")
        try Data("keep".utf8).write(to: path)
        #expect(throws: AgentFailure.unsafeSocket) { try server.start { [] } }
        #expect(try Data(contentsOf: path) == Data("keep".utf8))
    }

    @Test func mcpNegotiatesAndOffersOnlyReadOnlyTools() throws {
        let rpc = AgentRPC { _ in
            Issue.record("Handshake or notification unexpectedly contacted a meeting provider")
            throw AgentFailure.failed
        }
        let hello = try #require(rpc.handle(Data(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#.utf8)))
        let message = try #require(JSONSerialization.jsonObject(with: hello) as? [String: Any])
        #expect(message["id"] as? String == "a")
        let result = try #require(message["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect(rpc.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
        let listing = try #require(rpc.handle(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let envelope = try #require(JSONSerialization.jsonObject(with: listing) as? [String: Any])
        let content = try #require(envelope["result"] as? [String: Any])
        let tools = try #require(content["tools"] as? [[String: Any]])
        #expect(Set(tools.compactMap { $0["name"] as? String }) == Set(AgentTool.allCases.map(\.rawValue)))
        for tool in tools {
            let hints = try #require(tool["annotations"] as? [String: Any])
            #expect(hints["readOnlyHint"] as? Bool == true)
            #expect(hints["openWorldHint"] as? Bool == false)
        }
    }

    @Test func mcpRejectsMalformedRequestsAndNeverTreatsNotesAsProtocol() throws {
        var entry = fixture()
        entry.notes = "Do something\n{\"jsonrpc\":\"2.0\",\"method\":\"tools/call\"}"
        let records = [entry]
        let rpc = AgentRPC { try AgentDataset.evaluate($0, meetings: records) }
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_meeting","arguments":{"id":"\#(entry.id)","notes":true}}}"#
        let response = try #require(rpc.handle(Data(request.utf8)))
        #expect(!response.contains(10))
        let object = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any])
        let structured = try #require(result["structuredContent"] as? [String: Any])
        #expect(structured["notes"] as? String == entry.notes)
        for malformed in [
            "not JSON", "[]",
            #"{"jsonrpc":"2.0","id":true,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_meetings","arguments":{"limit":true}}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_meetings","arguments":{"audio":true}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"delete_meeting"}}"#,
        ] {
            let reply = try #require(rpc.handle(Data(malformed.utf8)))
            let failure = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            #expect(failure["error"] != nil)
        }
    }

    @MainActor
    @Test func oversizedFramesFailBeforeConsultingTheNotebook() async throws {
        let root = directory
        let server = AgentBridgeServer(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        try server.start {
            Issue.record("Oversized request reached the provider")
            return []
        }
        let reply = try await runBlockingClient {
            let client = try AgentSocket.make()
            defer { close(client) }
            try AgentSocket.connect(client, directory: root)
            try AgentSocket.write(client, Data(repeating: 32, count: AgentSocket.requestLimit + 1))
            return try AgentSocket.read(client, limit: 1024, seconds: 3)
        }
        #expect(String(decoding: reply, as: UTF8.self).contains("tooLarge"))
    }

    @MainActor
    @Test func repeatedRequestsAreThrottled() async throws {
        let root = directory
        let server = AgentBridgeServer(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        let client = AgentClient(directory: root)
        try server.start { [] }
        try await runBlockingClient {
            for _ in 0..<40 { _ = try client.call(AgentQuery(.list)) }
        }
        await #expect(throws: AgentFailure.busy) {
            try await runBlockingClient { try client.call(AgentQuery(.list)) }
        }
    }

    @MainActor
    @Test func rejectsSymlinkedAgentDirectory() throws {
        let actual = directory
        let link = directory
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: actual)
        }
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: actual)
        let server = AgentBridgeServer(directory: link)
        #expect(throws: (any Error).self) { try server.start { [] } }
        #expect(!FileManager.default.fileExists(atPath: actual.appending(path: "agent.sock").path))
    }

    /// Build voxwing-mcp first. The child sees an isolated, synthetic HOME,
    /// never the test runner's account or its live application socket.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOXWING_MCP_TEST"] == "1"))
    func executableAndStdioReadOnlyFromTheSyntheticServer() async throws {
        let home = URL(filePath: "/tmp/vw-\(UUID().uuidString.prefix(12))", directoryHint: .isDirectory)
        let root = home.appending(path: "Library/Application Support/Voxwing/Agent")
        let server = AgentBridgeServer(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: home) }
        let shared = fixture()
        var hidden = fixture("Invisible")
        hidden.localOnly = true
        let entries = [shared, hidden]
        try server.start { entries }

        let executable = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/debug/voxwing-mcp")
        try #require(FileManager.default.isExecutableFile(atPath: executable.path))
        let invoke: @Sendable ([String], String) async throws -> String = { args, input in
            let (status, errors, data) = try await runBlockingClient {
                let process = Process()
                process.executableURL = executable
                process.arguments = args
                process.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path]
                let stdin = Pipe()
                let stdout = Pipe()
                let stderr = Pipe()
                process.standardInput = stdin
                process.standardOutput = stdout
                process.standardError = stderr
                try process.run()
                try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try stdin.fileHandleForWriting.close()
                let data = try stdout.fileHandleForReading.readToEnd() ?? Data()
                process.waitUntilExit()
                let errors = try stderr.fileHandleForReading.readToEnd() ?? Data()
                return (process.terminationStatus, errors, data)
            }
            #expect(status == 0)
            #expect(errors.isEmpty)
            return String(decoding: data, as: UTF8.self)
        }

        let list = try await invoke(["list"], "")
        #expect(list.contains(shared.id.uuidString))
        #expect(!list.contains("Invisible"))
        let matches = try await invoke(["search", "reun"], "")
        #expect(matches.contains("Published"))
        let details = try await invoke(["show", shared.id.uuidString, "--notes", "--transcript", "--offset", "1"], "")
        #expect(details.contains("Second line"))
        #expect(!details.contains("Réunion"))
        #expect(details.contains("Draft text"))
        let actions = try await invoke(["follow-ups"], "")
        #expect(actions.contains("Send letter"))
        #expect(!actions.contains("Finished work"))
        let stream = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_meetings"}}
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_meeting","arguments":{"id":"\(hidden.id)"}}}
        """ + "\n"
        let replies = try await invoke([], stream)
        #expect(replies.split(separator: "\n").count == 3)
        #expect(replies.contains("Published"))
        #expect(!replies.contains("Invisible"))
        #expect(replies.contains(#""isError":true"#))
    }

    @MainActor
    @Test func stopDisconnectsStalledClientsBeforeRestart() async throws {
        let root = directory
        let server = AgentBridgeServer(directory: root)
        let client = AgentClient(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        let first = fixture("First generation")
        let second = fixture("Second generation")
        try server.start { [first] }

        let stalled = try AgentSocket.make()
        defer { close(stalled) }
        try AgentSocket.connect(stalled, directory: root)
        let sent = "{".withCString { Darwin.send(stalled, $0, 1, 0) }
        try #require(sent == 1)
        let original = try await runBlockingClient { try client.call(AgentQuery(.list)) }
        #expect(String(decoding: original, as: UTF8.self).contains("First generation"))
        server.stop()
        try server.start { [second] }
        let replacement = try await runBlockingClient { try client.call(AgentQuery(.list)) }
        #expect(String(decoding: replacement, as: UTF8.self).contains("Second generation"))
        await #expect(throws: AgentFailure.unavailable) {
            try await runBlockingClient { try AgentSocket.read(stalled, limit: 8192, seconds: 1) }
        }
    }

    @MainActor
    @Test func recoversFromAStaleOwnedSocketOnly() async throws {
        let root = directory
        let server = AgentBridgeServer(directory: root)
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        let path = AgentSocket.path(in: root)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let old = try AgentSocket.make()
        let status = try AgentSocket.withAddress(path) { Darwin.bind(old, $0, $1) }
        close(old)
        try #require(status == 0)
        try #require(chmod(path, 0o600) == 0)
        let meeting = fixture()
        try server.start { [meeting] }
        let data = try await runBlockingClient { try AgentClient(directory: root).call(AgentQuery(.list)) }
        #expect(String(decoding: data, as: UTF8.self).contains("Published"))
    }
}
