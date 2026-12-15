import Foundation

/// Identification is deliberately conservative. These cutoffs are heuristics for
/// labeling a transcript, never an identity or authentication guarantee.
enum VoiceMatcher {
    static let minimumSoloSeconds = 3.0
    static let minimumCosine: Float = 0.78
    static let minimumLead: Float = 0.10

    static func speakers(
        turns: [VoiceTurn], embeddings: [Int: [Float]], profiles: [VoiceProfile],
        windows: [Int: [[Float]]] = [:]
    ) -> [VoiceSpeaker] {
        let ids = Set(turns.map(\.speakerID)).sorted()
        let duration = VoiceTimeline(turns).soloSeconds
        var vectors: [Int: [Float]] = [:]
        for id in ids where duration[id, default: 0] >= minimumSoloSeconds {
            guard let centroid = embeddings[id].flatMap(normalized),
                consistent(centroid, windows: windows[id] ?? [])
            else { continue }
            vectors[id] = centroid
        }

        // Score once in both directions. Multiple samples of one profile are
        // alternative enrollments, not competing identities.
        var scores: [Int: [UUID: Float]] = [:]
        for profile in profiles {
            guard let reference = normalized(profile.embedding) else { continue }
            for (id, vector) in vectors {
                let score = cosine(vector, reference)
                scores[id, default: [:]][profile.id] = max(score, scores[id]?[profile.id] ?? -1)
            }
        }

        return ids.map { id in
            let candidates = scores[id] ?? [:]
            guard let best = candidates.max(by: { $0.value < $1.value }) else {
                return VoiceSpeaker(id: id, embedding: vectors[id])
            }
            let closeProfile = candidates.contains {
                $0.key != best.key && best.value - $0.value < minimumLead
            }
            let closeSpeaker = scores.contains {
                $0.key != id && best.value - ($0.value[best.key] ?? -1) < minimumLead
            }
            let confident = best.value >= minimumCosine && !closeProfile && !closeSpeaker
            return VoiceSpeaker(
                id: id, embedding: vectors[id], profileID: confident ? best.key : nil, similarity: best.value)
        }
    }

    // A centroid alone can average unrelated people into a confident match.
    // Compare the windows to an actual observation closest to that centroid.
    // Discard mixed clusters before offering either enrollment or a name.
    private static func consistent(_ centroid: [Float], windows: [[Float]]) -> Bool {
        guard windows.count >= 2 else { return true }
        let samples = windows.compactMap(normalized)
        guard let reference = samples.max(by: { cosine($0, centroid) < cosine($1, centroid) }) else {
            return false
        }
        let conflicting = samples.count { cosine($0, reference) < 0.40 }
        return conflicting * 10 < samples.count
    }

    private static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        min(1, max(-1, zip(a, b).reduce(Float.zero) { $0 + $1.0 * $1.1 }))
    }

    private static func normalized(_ vector: [Float]) -> [Float]? {
        // Community-1's WeSpeaker output is 256-dimensional. Fail closed on
        // malformed, stale, or incompatible profile data before taking a dot product.
        guard vector.count == 256 else { return nil }
        let norm = vector.reduce(0.0) { $0 + Double($1) * Double($1) }.squareRoot()
        guard norm.isFinite, norm > 1e-8 else { return nil }
        return vector.map { Float(Double($0) / norm) }
    }
}
