import Foundation

/// A quotation-based fallback for Macs without an available generative model.
/// Every proposed commitment, question and decision keeps its original source.
public enum LocalExtract {
    public static func recap(for meeting: Meeting) -> Recap {
        let eligible = meeting.utterances.filter { $0.text.trimmed.count > 6 }
        var result: [RecapItem] = []
        var seen = Set<String>()
        for line in eligible {
            let sentence = line.text.trimmed
            let key = sentence.normalized
            guard seen.insert(key).inserted else { continue }
            let kind: ItemKind
            if sentence.hasSuffix("?") || sentence.hasSuffix("？") {
                kind = .question
            } else if key.contains(/\b(i'll|i will|i can take|i'm going to|let me|je vais|je m'occupe|je peux prendre|ich werde|voy a)\b/) {
                kind = .action
            } else if key.contains(/\b(decided|agreed|we chose|approved|we're going with|let's go with|on a decide|on valide|retenu|beschlossen|acordamos)\b/) {
                kind = .decision
            } else if key.contains(/\b(blocked|risk|blocker|risque|bloque|obstacle|problem|probl[eè]me)\b/) {
                kind = .risk
            } else { continue }
            let body = String(sentence.prefix(550))
            result.append(RecapItem(kind: kind, body: body, owner: kind == .action ? line.speaker : nil, citation: line.id))
        }

        // Pick representative lines throughout, rather than a string of introductions.
        let candidates = eligible.filter { $0.text.count > 28 && $0.text.count < 330 }
        let pool = candidates.isEmpty ? eligible : candidates
        let examples = (0..<min(3, pool.count)).map { pool[$0 * pool.count / min(3, pool.count)] }
        let decisions = result.filter { $0.kind == .decision }.prefix(3).map(\.body)
        let summary = decisions.isEmpty ? examples.map { String($0.text.prefix(300)) } : decisions
        let overview = summary.isEmpty ? String(meeting.notes.trimmed.prefix(650)) : summary.joined(separator: " ")
        if result.isEmpty {
            result = examples.map { RecapItem(kind: .topic, body: String($0.text.prefix(550)), citation: $0.id) }
        }
        var recap = Recap(overview: overview, items: result, generatedBy: "Local excerpts")
        recap.includesNotes = summary.isEmpty && !overview.isEmpty
        return recap
    }

    public static func relatedLines(question: String, in meetings: [Meeting], limit: Int = 6) -> [(UUID, Utterance)] {
        if let kind = ItemKind.allCases.first(where: { $0.title.normalized == question.trimmed.normalized }) {
            var linked: [(UUID, Utterance)] = []
            for note in meetings {
                let cited = Set(note.recap.items.filter { $0.kind == kind && !$0.done }.compactMap(\.citation))
                linked += note.utterances.filter { cited.contains($0.id) }.map { (note.id, $0) }
            }
            if !linked.isEmpty { return Array(linked.prefix(max(0, limit))) }
        }
        let words = words(in: question)
        var matches: [(UUID, Utterance, Int)] = []
        for note in meetings {
            for line in note.utterances {
                let score = words.intersection(self.words(in: line.text + " " + note.label(line.speaker))).count
                if score > 0 { matches.append((note.id, line, score)) }
            }
        }
        return matches.sorted { $0.2 > $1.2 }.prefix(max(0, limit)).map { ($0.0, $0.1) }
    }

    private static func words(in phrase: String) -> Set<String> {
        let stop: Set<String> = ["the", "and", "have", "what", "for", "are", "was", "did", "that", "can", "you",
                                 "who", "where", "why", "how", "when", "will", "would", "could", "should", "our",
                                 "les", "des", "sur", "qui", "que", "est"]
        return Set(phrase.normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { $0.count > 2 && !stop.contains($0) })
    }
}

extension String {
    public var normalized: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
    }
}
