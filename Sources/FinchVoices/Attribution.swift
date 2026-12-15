import Foundation

extension VoiceAnalysis {
    /// Preserve ASR boundaries and order. Feed word timings when available, then group
    /// the result. A phrase without finer timestamps is never split by guessing word times.
    public func attribute(_ text: [VoiceText]) -> [VoiceLine] {
        let timeline = VoiceTimeline(turns)
        return text.map { timeline.attribute($0) }
    }
}

/// Turns can be nested and unsorted. Split the timeline only at actual turn boundaries
/// so overlapping turns from the same speaker never count as two people or twice the audio.
struct VoiceTimeline {
    private struct Event {
        let time: Double
        let speaker: Int
        let delta: Int
    }

    private struct Interval {
        let start: Double
        let end: Double
        let solo: Int?
    }

    private var intervals: [Interval] = []
    private(set) var soloSeconds: [Int: Double] = [:]

    init(_ turns: [VoiceTurn]) {
        var events: [Event] = []
        for turn in turns where turn.start.isFinite && turn.end.isFinite && turn.end > turn.start {
            events.append(Event(time: turn.start, speaker: turn.speakerID, delta: 1))
            events.append(Event(time: turn.end, speaker: turn.speakerID, delta: -1))
        }
        events.sort { $0.time < $1.time }
        var active: [Int: Int] = [:]
        var start = 0.0
        for event in events {
            if !active.isEmpty, event.time > start {
                let solo = active.count == 1 ? active.keys.first : nil
                intervals.append(Interval(start: start, end: event.time, solo: solo))
                if let solo { soloSeconds[solo, default: 0] += event.time - start }
            }
            active[event.speaker, default: 0] += event.delta
            if active[event.speaker] == 0 { active.removeValue(forKey: event.speaker) }
            start = event.time
        }
    }

    func attribute(_ item: VoiceText) -> VoiceLine {
        var solo: [Int: Double] = [:]
        var speech = 0.0
        var overlap = false
        if item.start.isFinite, item.end.isFinite, item.end > item.start {
            for span in intervals[firstEnding(after: item.start)...] {
                guard span.start < item.end else { break }
                let duration = min(span.end, item.end) - max(span.start, item.start)
                speech += duration
                if let id = span.solo {
                    solo[id, default: 0] += duration
                } else {
                    overlap = true
                }
            }
        }

        // A sliver of adjacent speech or an even handover does not identify a speaker.
        let speaker = solo.first { $0.value >= 0.6 * speech && $0.value >= 0.3 * (item.end - item.start) }
        return VoiceLine(
            start: item.start, end: item.end, text: item.text, speakerID: speaker?.key, overlap: overlap)
    }

    private func firstEnding(after time: Double) -> Int {
        var low = 0
        var high = intervals.count
        while low < high {
            let middle = low + (high - low) / 2
            if intervals[middle].end <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}

extension VoiceLine {
    /// Join adjacent words on the same track into readable lines without crossing speaker changes.
    public static func grouped(_ lines: [VoiceLine]) -> [VoiceLine] {
        var result: [VoiceLine] = []
        for line in lines {
            guard let last = result.last, last.speakerID == line.speakerID,
                line.start >= last.start, line.start - last.end < 0.9,
                line.end - last.start < 15, last.text.count < 150,
                last.text.last.map({ !".?!…".contains($0) }) == true
            else {
                result.append(line)
                continue
            }
            let separator = line.text.first.map { ",.!?:;…".contains($0) } == true ? "" : " "
            result[result.count - 1] = VoiceLine(
                start: last.start, end: max(last.end, line.end), text: last.text + separator + line.text,
                speakerID: last.speakerID, overlap: last.overlap || line.overlap)
        }
        return result
    }

    /// Apply to grouped phrases on a common clock. Keep short acknowledgments, partial
    /// matches and later repetitions. Only discard a close, near-synchronous copy.
    public static func removingEcho(microphone: [VoiceLine], remote: [VoiceLine]) -> [VoiceLine] {
        func key(_ line: VoiceLine) -> String? {
            let words = line.text.lowercased().split { !$0.isLetter && !$0.isNumber }
            guard words.count >= 3 else { return nil }
            let key = words.joined(separator: " ")
            return key.count >= 12 ? key : nil
        }

        var references: [String: [VoiceLine]] = [:]
        for line in remote {
            if let key = key(line) { references[key, default: []].append(line) }
        }
        return microphone.filter { line in
            guard let key = key(line), let candidates = references[key] else { return true }
            return !candidates.contains { candidate in
                let common = min(candidate.end, line.end) - max(candidate.start, line.start)
                let longer = max(candidate.end - candidate.start, line.end - line.start)
                return longer > 0 && common >= 0.7 * longer
                    && (-0.15...0.65).contains(line.start - candidate.start)
            }
        }
    }
}
