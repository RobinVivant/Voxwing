import Foundation

public enum CallEvent: Equatable, Sendable {
    case started(AudioApplication)
    case ended(AudioApplication)
}

/// Feed snapshots periodically. Detection is a heuristic, never permission to start a recording.
public struct CallDetector: Sendable {
    private struct Observation: Sendable {
        var application: AudioApplication
        var firstSeen: Date
        var idleSince: Date?
        var announced = false
        var suppressed = false
    }

    private let startDelay: TimeInterval
    private let endDelay: TimeInterval
    private let additionalApps: Set<String>
    private let includeUnknownApps: Bool
    private var observed: [String: Observation] = [:]

    public init(startDelay: TimeInterval = 3, endDelay: TimeInterval = 15,
                additionalApps: Set<String> = [], includeUnknownApps: Bool = false) {
        self.startDelay = max(0, startDelay)
        self.endDelay = max(0, endDelay)
        self.additionalApps = Set(additionalApps.map { $0.lowercased() })
        self.includeUnknownApps = includeUnknownApps
    }

    /// Prevent a second prompt for this call, including through brief interruptions.
    public mutating func dismiss(_ bundleID: String) {
        observed[bundleID.lowercased()]?.suppressed = true
    }

    public mutating func update(_ applications: [AudioApplication], excluding: Set<String> = [],
                                now: Date = Date()) -> [CallEvent] {
        let excluded = Set(excluding.map { $0.lowercased() })
        var active: Set<String> = []
        var events: [CallEvent] = []
        for app in applications {
            let key = app.bundleID.lowercased()
            guard app.hasInput, app.hasOutput, AudioApplication.canAppear(key),
                  includeUnknownApps || app.isCallApp || additionalApps.contains(key) else { continue }
            active.insert(key)
            var observation = observed[key] ?? Observation(application: app, firstSeen: now)
            observation.idleSince = nil
            observation.application = app
            if excluded.contains(key) { observation.suppressed = true }
            if !observation.announced && !observation.suppressed,
               now.timeIntervalSince(observation.firstSeen) >= startDelay {
                observation.announced = true
                events.append(.started(app))
            }
            observed[key] = observation
        }
        for key in observed.keys.sorted() where !active.contains(key) {
            guard var observation = observed[key] else { continue }
            let idleSince = observation.idleSince ?? now
            if (!observation.announced && !observation.suppressed) || now.timeIntervalSince(idleSince) >= endDelay {
                if observation.announced { events.append(.ended(observation.application)) }
                observed[key] = nil
            } else {
                observation.idleSince = idleSince
                observed[key] = observation
            }
        }
        return events
    }
}
