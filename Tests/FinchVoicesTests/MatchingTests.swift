import Foundation
import Testing
@testable import FinchVoices

struct MatchingTests {
    private let id = UUID()

    private func vector(_ x: Float = 1, _ y: Float = 0) -> [Float] {
        [x, y] + [Float](repeating: 0, count: 254)
    }

    private func candidate(_ profiles: [VoiceProfile], embedding: [Float]? = nil) throws -> VoiceSpeaker {
        let speakers = VoiceMatcher.speakers(
            turns: [VoiceTurn(start: 0, end: 5, speakerID: 1)],
            embeddings: [1: embedding ?? vector()], profiles: profiles)
        return try #require(speakers.first)
    }

    @Test func matchesOnlyExplicitProfilesAndNormalizesVectors() throws {
        let enrolled = VoiceProfile(id: id, embedding: vector(4))
        let serialized = try JSONEncoder().encode(enrolled)
        let profile = try JSONDecoder().decode(VoiceProfile.self, from: serialized)
        let speaker = try candidate([profile], embedding: vector(8))
        #expect(speaker.profileID == id)
        #expect(speaker.similarity == 1)
        #expect(speaker.embedding == vector())
        let anonymous = try candidate([])
        #expect(anonymous.profileID == nil)
        #expect(anonymous.similarity == nil)
    }

    @Test func rejectsWeakNearTieOrInvalidEvidence() throws {
        let enrolled = VoiceProfile(id: id, embedding: vector())
        let other = VoiceProfile(id: UUID(), embedding: vector(1, 0.1))
        #expect(try candidate([enrolled, other]).profileID == nil)
        #expect(try candidate([enrolled], embedding: vector(0.6, 0.8)).profileID == nil)
        #expect(try candidate([VoiceProfile(id: id, embedding: [1])]).profileID == nil)
        for invalid in [vector(.nan), vector(.infinity), vector(0), [], [1]] {
            let result = try candidate([enrolled], embedding: invalid)
            #expect(result.profileID == nil)
            #expect(result.embedding == nil)
        }
    }

    @Test func refusesToEnrollOverlappingOrVeryShortSamples() {
        let speakers = VoiceMatcher.speakers(
            turns: [
                VoiceTurn(start: 0, end: 8, speakerID: 1),
                VoiceTurn(start: 1, end: 8, speakerID: 2),
                VoiceTurn(start: 9, end: 9.5, speakerID: 3),
            ],
            embeddings: [1: vector(), 2: vector(), 3: vector()],
            profiles: [VoiceProfile(id: id, embedding: vector())])
        #expect(speakers.map(\.id) == [1, 2, 3])
        #expect(speakers.allSatisfy { $0.embedding == nil && $0.profileID == nil })
    }

    @Test func competingSpeakersCannotBothClaimTheSamePerson() {
        let speakers = VoiceMatcher.speakers(
            turns: [
                VoiceTurn(start: 0, end: 5, speakerID: 1),
                VoiceTurn(start: 6, end: 12, speakerID: 2),
            ],
            embeddings: [1: vector(), 2: vector(1, 0.06)],
            profiles: [VoiceProfile(id: id, embedding: vector())])
        #expect(speakers.allSatisfy { $0.profileID == nil })
    }

    @Test func aMergedClusterDoesNotInheritTheLouderSpeakersName() throws {
        // A plausible centroid can hide two incompatible voices. Compare the
        // windows even if one of those people has never enrolled.
        let speakers = VoiceMatcher.speakers(
            turns: [VoiceTurn(start: 0, end: 12, speakerID: 1)],
            embeddings: [1: vector(0.82, 0.57)],
            profiles: [VoiceProfile(id: id, embedding: vector())],
            windows: [1: [vector(0, 1), vector(0, 1), vector(), vector(), vector()]])
        let speaker = try #require(speakers.first)
        #expect(speaker.profileID == nil)
        #expect(speaker.embedding == nil)
    }
}
