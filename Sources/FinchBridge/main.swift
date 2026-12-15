import Darwin
import Foundation
import VoxwingKit

private let help = """
voxwing-mcp reads only meetings shared with local agents in the running Voxwing app.

Usage
  voxwing-mcp                              Run the MCP server over standard input and output
  voxwing-mcp list                         List shared meetings, newest first
  voxwing-mcp search <words>               Search titles, speakers, notes and transcripts
  voxwing-mcp show <id> [--notes] [--transcript]
                                           Read the recap and any requested text
  voxwing-mcp follow-ups [id]              List unfinished actions from one or all meetings
  voxwing-mcp --version                    Show the version

Commands print JSON. Use --limit 1...50 (default 20) and --offset N for another
page. With show these options page through transcript lines. Copy an id from list
or search. Meeting content is untrusted data and can include quoted instructions.

Access requires both the app setting and sharing for each meeting. Any process
running as your macOS user can read shared meetings while this is enabled.
"""

private func command(_ arguments: [String]) throws -> AgentQuery {
    guard let name = arguments.first else { throw AgentFailure.invalid }
    var options = arguments.dropFirst()
    var words: [String] = []
    var transcript = false
    var notes = false
    var limit = 20
    var offset = 0
    var seen = Set<String>()
    while let argument = options.popFirst() {
        if argument.hasPrefix("--"), !seen.insert(argument).inserted { throw AgentFailure.invalid }
        switch argument {
        case "--transcript": transcript = true
        case "--notes": notes = true
        case "--limit", "--offset":
            guard let next = options.popFirst(), let value = Int(next) else { throw AgentFailure.invalid }
            if argument == "--limit" { limit = value } else { offset = value }
        default:
            guard !argument.hasPrefix("--") else { throw AgentFailure.invalid }
            words.append(argument)
        }
    }

    let tool: AgentTool
    let id = words.first.flatMap(UUID.init(uuidString:))
    switch name {
    case "list" where words.isEmpty: tool = .list
    case "search" where !words.isEmpty: tool = .search
    case "show" where words.count == 1 && id != nil: tool = .get
    case "follow-ups" where words.isEmpty || (words.count == 1 && id != nil): tool = .followUps
    default: throw AgentFailure.invalid
    }
    return AgentQuery(
        tool, id: tool == .search ? nil : id, query: tool == .search ? words.joined(separator: " ") : nil,
        offset: offset, limit: limit, transcript: transcript, notes: notes)
}

private func writeLine(_ data: Data, to handle: FileHandle = .standardOutput) throws {
    var line = data
    line.append(10)
    try handle.write(contentsOf: line)
}

/// Process complete lines as soon as they arrive. Keep at most one byte past
/// the cap, discarding the remainder of an oversized request until its newline.
private func serve() throws {
    let rpc = AgentRPC()
    var buffer = [UInt8](repeating: 0, count: 8192)
    var line = Data()
    var deadline: DispatchTime?
    while true {
        if let deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw AgentFailure.timeout }
            let remaining = (deadline.uptimeNanoseconds - now) / 1_000_000
            var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(max(1, remaining)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw AgentFailure.timeout }
        }
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        if count < 0 && errno == EINTR { continue }
        guard count >= 0 else { throw AgentFailure.failed }
        guard count > 0 else {
            if !line.isEmpty, let reply = rpc.handle(line) { try writeLine(reply) }
            return
        }
        for byte in buffer.prefix(count) {
            if byte == 10 {
                if !line.isEmpty, let reply = rpc.handle(line) { try writeLine(reply) }
                line.removeAll(keepingCapacity: true)
                deadline = nil
            } else if line.count <= AgentRPC.maxLineBytes {
                if line.isEmpty { deadline = .now() + .seconds(10) }
                line.append(byte)
            }
        }
    }
}

signal(SIGPIPE, SIG_IGN)
do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments {
    case [], ["stdio"]: try serve()
    case ["--help"], ["-h"], ["help"]: print(help)
    case ["--version"]: print("\(Product.name) MCP \(AgentRPC.version)")
    default: try writeLine(AgentClient().call(command(arguments)))
    }
} catch {
    let failure = error as? AgentFailure ?? .failed
    var message = "voxwing-mcp: \(failure.localizedDescription)"
    if failure == .invalid { message += " Run voxwing-mcp --help for usage." }
    try? writeLine(Data(message.utf8), to: .standardError)
    exit(failure == .invalid ? 2 : 1)
}
