import AppKit
import ApplicationServices
import EventKit
import Foundation

/// A read-only occurrence. Calendar notes, locations, and participant email addresses
/// never leave the calendar adapter.
public struct CalendarMeeting: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let names: [String]
    public let joinURL: URL?
    public let calendarName: String

    public init(id: String, title: String, start: Date, end: Date, names: [String] = [],
                joinURL: URL? = nil, calendarName: String = "") {
        self.id = id
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.isEmpty ? "Untitled meeting" : trimmed
        self.start = start
        self.end = end
        self.joinURL = joinURL.flatMap { MeetingLink.accepts($0) ? $0 : nil }
        self.calendarName = calendarName
        var seen = Set<String>()
        self.names = names.compactMap { candidate in
            let name = candidate.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !name.isEmpty, name.count <= 100, !name.contains("@"), !name.contains("://"),
                  name.unicodeScalars.contains(where: CharacterSet.letters.contains),
                  seen.insert(name.lowercased()).inserted else { return nil }
            return name
        }
    }

    static func occurrence(
        id: String, title: String, start: Date, end: Date, allDay: Bool, declined: Bool, canceled: Bool, now: Date,
        names: @autoclosure () -> [String], joinURL: @autoclosure () -> URL? = nil,
        calendarName: String = "", originalStart: Date? = nil
    ) -> Self? {
        guard !allDay, !declined, !canceled, start < end, end > now, start < now.addingTimeInterval(86_400)
        else { return nil }
        let occurrence = (originalStart ?? start).timeIntervalSinceReferenceDate.bitPattern
        return Self(id: "\(id):\(occurrence)", title: title, start: start, end: end, names: names(),
                    joinURL: joinURL(), calendarName: calendarName)
    }
}

@MainActor
public final class MeetingCalendar {
    private lazy var store = EKEventStore()

    public init() {}

    public var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// Call only from the user's calendar opt-in action.
    public func request() async throws -> Bool {
        if authorized { return true }
        guard Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil else {
            return false
        }
        return try await store.requestFullAccessToEvents()
    }

    /// The caller checks the calendar preference. This method never prompts for access.
    public func upcoming(now: Date = Date()) -> [CalendarMeeting] {
        guard authorized else { return [] }
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(86_400), calendars: nil)
        var seen = Set<String>()
        return store.events(matching: predicate).compactMap { event -> CalendarMeeting? in
            guard let start = event.startDate, let end = event.endDate, let calendar = event.calendar else { return nil }
            let attendees = event.attendees ?? []
            let declined = attendees.contains { $0.isCurrentUser && $0.participantStatus == .declined }
            let meeting = CalendarMeeting.occurrence(
                id: "\(calendar.calendarIdentifier):\(event.calendarItemIdentifier)",
                title: event.title ?? "", start: start, end: end, allDay: event.isAllDay,
                declined: declined, canceled: event.status == .canceled, now: now,
                names: Self.names(attendees, organizer: event.organizer),
                joinURL: MeetingLink.first(url: event.url, location: event.location, notes: event.notes),
                calendarName: calendar.title, originalStart: event.occurrenceDate
            )
            guard let meeting, seen.insert(meeting.id).inserted else { return nil }
            return meeting
        }.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
    }

    private static func names(_ attendees: [EKParticipant], organizer: EKParticipant?) -> [String] {
        (attendees + [organizer].compactMap { $0 }).compactMap { person in
            guard !person.isCurrentUser, person.participantStatus != .declined,
                  person.participantType == .person || person.participantType == .unknown else { return nil }
            return person.name
        }
    }
}

enum MeetingLink {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func first(url: URL?, location: String?, notes: String?) -> URL? {
        if let url, accepts(url) { return url }
        guard let detector else { return nil }
        for field in [location, notes].compactMap({ $0 }) {
            let text = String(field.prefix(65_536))
            let range = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: range) {
                if let url = match.url, accepts(url) { return url }
            }
        }
        return nil
    }

    /// A recognized service and a join route are both required. Do not follow
    /// redirects or try to extract a destination from another service's query.
    static func accepts(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= 4096,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.percentEncodedHost?.lowercased() == host,
              !host.hasPrefix("."), !host.contains(".."),
              !parts.path.contains("\\"), !parts.path.contains("//"),
              parts.path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let route = parts.path.lowercased().split(separator: "/")
        guard let first = route.first, !route.contains("."), !route.contains("..") else { return false }
        func under(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if host == "meet.google.com" {
            return (route.count == 1 && first.wholeMatch(of: /[a-z]{3}-[a-z]{4}-[a-z]{3}/) != nil)
                || (route.count == 2 && first == "lookup")
        }
        if under("zoom.us") || under("zoom.com") || under("zoomgov.com") {
            if route.count == 2 {
                if first == "my" { return true }
                return ["j", "s", "w"].contains(first) && route[1].wholeMatch(of: /[0-9]{6,15}/) != nil
            }
            return route.count == 3 && first == "wc" && (route[1] == "join" || route[2] == "join")
        }
        if ["teams.microsoft.com", "teams.microsoft.us", "teams.live.com", "teams.cloud.microsoft"].contains(host) {
            return (route.count == 2 && first == "meet")
                || (route.count >= 3 && first == "l" && route[1] == "meetup-join")
        }
        if under("webex.com") {
            return (route.count == 2 && (first == "meet" || first == "join"))
                || (route.last == "j.php" && parts.queryItems?.contains { $0.name.uppercased() == "MTID" } == true)
        }
        switch host {
        case "facetime.apple.com": return first == "join" && parts.fragment != nil
        case "global.gotomeeting.com": return first == "join" && route.count == 2
        case "meet.goto.com", "meet.jit.si", "whereby.com", "chime.aws": return route.count == 1
        default: return false
        }
    }
}

/// Best-effort suggestions from explicit speaker indicators in the selected call
/// app. No browser pages, screenshots, editable fields, or accessibility values.
public enum ParticipantHints {
    public static var authorized: Bool { AXIsProcessTrusted() }

    @MainActor
    public static func request() -> Bool {
        // The SDK exposes kAXTrustedCheckOptionPrompt as a mutable C global.
        // Use its verified string value so the request stays Swift 6 concurrency-safe.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    public static func supports(_ bundleID: String) -> Bool {
        [
            "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2", "com.apple.facetime",
            "com.cisco.webexmeetingsapp", "com.cisco.webex2", "com.cisco.spark"
        ].contains(bundleID.lowercased())
    }

    public static func currentSpeaker(bundleID: String) async -> String? {
        guard supports(bundleID), authorized, !Task.isCancelled,
              let pid = await foregroundPID(bundleID: bundleID) else { return nil }
        let scan = Task.detached(priority: .utility) { SpeakerProbe(pid: pid).read() }
        let result = await withTaskCancellationHandler {
            await scan.value
        } onCancel: { scan.cancel() }
        guard !Task.isCancelled, authorized, await foregroundPID(bundleID: bundleID) == pid else { return nil }
        return result
    }

    @MainActor
    private static func foregroundPID(bundleID: String) -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.isActive, !app.isTerminated,
              app.bundleIdentifier?.lowercased() == bundleID.lowercased() else { return nil }
        return app.processIdentifier
    }

    static func speaker(in labels: [String]) -> String? {
        var result: String?
        for label in labels {
            guard let name = parse(label) else { continue }
            if let result, result.lowercased() != name.lowercased() { return nil }
            result = result ?? name
        }
        return result
    }

    private static func parse(_ raw: String) -> String? {
        guard raw.utf8.count <= 256, !raw.contains(where: \.isNewline) else { return nil }
        let label = raw.trimmingCharacters(in: .whitespaces)
        let options: String.CompareOptions = [.caseInsensitive, .regularExpression]
        let candidate: Substring
        if let match = label.range(of: #"^(?:active speaker|speaking|talking)\s*:\s*"#, options: options) {
            candidate = label[match.upperBound...]
        } else if let match = label.range(
            of: #"(?: is (?:currently )?(?:speaking|talking)|, (?:speaking|talking|active speaker))\.?$"#,
            options: options
        ) {
            candidate = label[..<match.lowerBound]
        } else {
            return nil
        }
        let words = candidate.split(whereSeparator: \.isWhitespace)
        let name = words.joined(separator: " ")
        let reserved: Set<String> = [
            "you", "me", "myself", "unknown", "someone", "person", "participant", "host", "and", "or", "is", "not",
            "active", "speaker", "speaking", "talking", "muted", "unmuted", "screen", "share", "sharing", "audio",
            "video", "microphone", "chat", "meeting", "view", "nobody", "none", "presenting", "call"
        ]
        guard (2...64).contains(name.count), words.count <= 5,
              !words.contains(where: { reserved.contains($0.lowercased()) }),
              name.range(of: #"^\p{L}[\p{L}\p{M} .’'-]*[\p{L}\p{M}]\.?$"#, options: .regularExpression) != nil
        else { return nil }
        return name
    }
}

private struct SpeakerProbe {
    let pid: pid_t
    private let deadline = ContinuousClock.now.advanced(by: .milliseconds(180))
    private let nodeLimit = 96
    private let depthLimit = 8
    private var inBudget: Bool { !Task.isCancelled && ContinuousClock.now < deadline }

    func read() -> String? {
        let app = AXUIElementCreateApplication(pid)
        guard prepare(app), let value = attribute(kAXFocusedWindowAttribute, of: app),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = unsafeDowncast(value, to: AXUIElement.self)
        guard prepare(window), attribute(kAXMinimizedAttribute, of: window) as? Bool != true,
              let bounds = frame(of: window) else { return nil }
        let controls = [kAXButtonRole, kAXGroupRole, kAXImageRole, kAXMenuButtonRole, kAXCheckBoxRole, kAXRadioButtonRole]
        let containers = [kAXWindowRole, kAXGroupRole, kAXSplitGroupRole, kAXToolbarRole]
        var pending: [(AXUIElement, Int)] = [(window, 0)]
        var labels: [String] = []
        var index = 0
        while index < pending.count {
            guard inBudget else { return nil }
            let (node, depth) = pending[index]
            index += 1
            guard prepare(node), let role = attribute(kAXRoleAttribute, of: node) as? String else { continue }
            if controls.contains(role), let frame = frame(of: node), frame.intersects(bounds) {
                for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
                    if let label = attribute(key, of: node) as? String, label.utf8.count <= 256 {
                        labels.append(label)
                    }
                }
            }
            // Restrict descent to native layout containers. In particular, never
            // walk web areas, chat lists, text documents, or other windows.
            guard containers.contains(role), depth < depthLimit else { continue }
            let remaining = nodeLimit - pending.count
            guard let children = children(of: node, limit: remaining) else { return nil }
            pending.append(contentsOf: children.map { ($0, depth + 1) })
        }
        guard inBudget else { return nil }
        return ParticipantHints.speaker(in: labels)
    }

    private func prepare(_ element: AXUIElement) -> Bool {
        var owner: pid_t = 0
        return inBudget && AXUIElementGetPid(element, &owner) == .success && owner == pid
            && AXUIElementSetMessagingTimeout(element, 0.025) == .success
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard inBudget, AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func children(of element: AXUIElement, limit: Int) -> [AXUIElement]? {
        for name in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
            guard inBudget else { return nil }
            var value: CFArray?
            let status = AXUIElementCopyAttributeValues(element, name as CFString, 0, limit + 1, &value)
            if status == .attributeUnsupported { continue }
            if status == .noValue { return [] }
            guard status == .success, let children = value as? [AXUIElement], children.count <= limit else { return nil }
            return children
        }
        return []
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let point = attribute(kAXPositionAttribute, of: element), CFGetTypeID(point) == AXValueGetTypeID(),
              let dimensions = attribute(kAXSizeAttribute, of: element), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(point, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(dimensions, to: AXValue.self), .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
