import Foundation

public enum AgentFailure: String, LocalizedError, Sendable {
    case unavailable, unsafeSocket, alreadyRunning, invalid, notFound, tooLarge, timeout, busy, changed, failed

    public var errorDescription: String? {
        switch self {
        case .unavailable: "Open Voxwing and enable local agent access in Settings."
        case .unsafeSocket: "The local agent socket is unsafe or its path is too long."
        case .alreadyRunning: "Another copy of Voxwing is already serving local agents."
        case .invalid: "Check the tool arguments and use a page size between 1 and 50."
        case .notFound: "This meeting is unavailable or has not been shared with agents."
        case .tooLarge: "The request or response is too large. Request a smaller page."
        case .timeout: "Voxwing did not respond in time."
        case .busy: "Voxwing is handling other agent requests. Try again shortly."
        case .changed: "Sharing changed during this request. Try again."
        case .failed: "Voxwing could not complete this read."
        }
    }
}

public enum AgentTool: String, Codable, CaseIterable, Sendable {
    case list = "list_meetings"
    case search = "search_meetings"
    case get = "get_meeting"
    case followUps = "list_follow_ups"
}

/// One request per local connection. The app validates it even if the caller
/// bypassed the bundled executable and addressed the socket directly.
public struct AgentQuery: Codable, Sendable {
    let tool: AgentTool
    let id: UUID?
    let query: String?
    let offset: Int
    let limit: Int
    let transcript: Bool
    let notes: Bool

    public init(
        _ tool: AgentTool, id: UUID? = nil, query: String? = nil,
        offset: Int = 0, limit: Int = 20, transcript: Bool = false, notes: Bool = false
    ) {
        self.tool = tool
        self.id = id
        self.query = query
        self.offset = offset
        self.limit = limit
        self.transcript = transcript
        self.notes = notes
    }

    func validate() throws {
        guard (0...1_000_000).contains(offset), (1...50).contains(limit),
            (tool == .get || (!transcript && !notes)),
            (id == nil || tool == .get || tool == .followUps),
            (tool != .get || id != nil),
            (tool == .search) == (query != nil)
        else { throw AgentFailure.invalid }
        if let query {
            guard query.utf8.count <= 512, query.contains(where: { $0.isLetter || $0.isNumber }) else {
                throw AgentFailure.invalid
            }
        }
    }
}
