import Foundation
import Testing
@testable import FinchIntelligence

struct CodexTransportTests {
    @Test func readsShortRepliesWhileTheServerKeepsThePipeOpen() throws {
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        let stream = CodexPipe(input: writer, output: pipe.fileHandleForReading)
        // Closing the writer after a deadline unblocks a regressed full-buffer read. The
        // second write must succeed before that happens, just as on a live RPC connection.
        let deadline = DispatchWorkItem { try? writer.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: deadline)
        defer {
            deadline.cancel()
            try? writer.close()
        }
        try stream.write(["id": 1])
        #expect(try stream.read()["id"] as? Int == 1)
        try stream.write(["id": 2])
        try stream.write(["id": 3])
        #expect(try stream.read()["id"] as? Int == 2)
        #expect(try stream.read()["id"] as? Int == 3)
    }

    @Test func sandboxHidesConfigAndHistoryButAllowsTheRestrictedCatalog() throws {
        // Exercise the real Seatbelt policy with a harmless system binary and synthetic files.
        // No CLI, account, model or network access is required.
        let files = FileManager.default
        let parent = try #require(files.temporaryDirectory.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        let root = URL(fileURLWithPath: parent).appendingPathComponent(UUID().uuidString)
        let work = root.appendingPathComponent("private")
        let home = root.appendingPathComponent("fixture")
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        let model = ModelDescriptor(id: "fixture-model", name: "test", supportsAudio: true)
        let args = try CodexProcess.arguments(executable: "/bin/cat", work: work, home: home, model: model)
        #expect(!args.contains { $0.contains(model.id) })
        let index = try #require(args.firstIndex(of: "app-server"))
        func read(_ file: URL) throws -> (Int32, Data) {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.arguments = Array(args.prefix(index)) + [file.path]
            process.currentDirectoryURL = work
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let content = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            return (process.terminationStatus, content)
        }
        let (status, data) = try read(work.appendingPathComponent("models.json"))
        try #require(status == 0)
        let catalog = try #require(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
        let entry = try #require(catalog["models"]?.first)
        #expect(entry["shell_type"] as? String == "disabled")
        #expect(entry["tool_mode"] as? String == "direct")
        #expect(entry["experimental_supported_tools"] as? [String] == [])
        #expect(entry["apply_patch_tool_type"] == nil)
        for name in ["config.toml", "history.jsonl", "AGENTS.md", "hooks.json"] {
            let file = home.appendingPathComponent(name)
            try Data("private".utf8).write(to: file)
            let (denied, result) = try read(file)
            #expect(denied != 0)
            #expect(result.isEmpty)
        }
    }
}
