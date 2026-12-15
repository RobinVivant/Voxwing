import Foundation
import Testing
@testable import FinchEngine

struct MeetingHintsTests {
    @Test func includesOngoingAndUpcomingOccurrencesOnly() throws {
        let now = Date(timeIntervalSinceReferenceDate: 750_000_000)
        func occurrence(_ start: TimeInterval, _ end: TimeInterval,
                        allDay: Bool = false, declined: Bool = false, canceled: Bool = false) -> CalendarMeeting? {
            CalendarMeeting.occurrence(
                id: "series", title: "Work session",
                start: now.addingTimeInterval(start), end: now.addingTimeInterval(end),
                allDay: allDay, declined: declined, canceled: canceled, now: now,
                names: [" María  Diaz ", " MARÍA DIAZ", "Cairo", "", "private@example.test"]
            )
        }
        let ongoing = try #require(occurrence(-300, 900))
        let upcoming = try #require(occurrence(3000, 3300))
        #expect(ongoing.id != upcoming.id)
        #expect(ongoing.names == ["María Diaz", "Cairo"])
        #expect(occurrence(-300, 0) == nil)
        #expect(occurrence(120, 110) == nil)
        #expect(occurrence(86400, 86700) == nil)
        #expect(occurrence(0, 60, allDay: true) == nil)
        #expect(occurrence(0, 60, declined: true) == nil)
        #expect(occurrence(0, 60, canceled: true) == nil)
    }

    @Test func prioritizesEventURLThenLocationThenNotes() {
        let explicit = URL(string: "https://meet.google.com/abc-defg-hij?authuser=1")
        let location = "Meeting on https://us02web.zoom.us/j/123456789?pwd=ABC"
        let notes = "Open <https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0>."
        #expect(MeetingLink.first(url: explicit, location: location, notes: notes) == explicit)
        let irrelevant = URL(string: "https://example.test/agenda")
        #expect(MeetingLink.first(url: irrelevant, location: location, notes: notes)?.absoluteString
                == "https://us02web.zoom.us/j/123456789?pwd=ABC")
        #expect(MeetingLink.first(url: nil, location: nil, notes: notes)?.host == "teams.microsoft.com")
        #expect(MeetingLink.first(url: nil, location: nil, notes: "https://example.webex.com/meet/room")?.host
                == "example.webex.com")
    }

    @Test(arguments: [
        "http://meet.google.com/abc-defg-hij",
        "zoommtg://zoom.us/j/123456789",
        "https://notzoom.us/j/123456789",
        "https://zoom.us.example.test/j/123456789",
        "https://zoom.us@example.test/j/123456789",
        "https://nobody@zoom.us/j/123456789",
        "https://zoom.us:8443/j/123456789",
        "https://zoom.us/redirect?to=https://example.test",
        "https://teams.microsoft.com.evil.test/l/meetup-join/token",
        "https://meet.google.com/abc-defg-hij/../../redirect",
        "https://example.test/?next=https://zoom.us/j/123456789",
        "file:///Users/example/meeting.txt"
    ])
    func unsafeOrNonMeetingLinksAreNeverOffered(_ raw: String) {
        #expect(MeetingLink.first(url: URL(string: raw), location: raw, notes: raw) == nil)
    }

    @Test func onlyAnExplicitUnambiguousSpeakerNameIsAccepted() {
        #expect(ParticipantHints.speaker(in: ["Mute", "Active speaker: Ada Lovelace"]) == "Ada Lovelace")
        #expect(ParticipantHints.speaker(in: ["Speaking: Renée O'Neil", "RENÉE O'NEIL is speaking"]) == "Renée O'Neil")
        #expect(ParticipantHints.speaker(in: ["Talking: 李文"]) == "李文")
        #expect(ParticipantHints.speaker(in: ["Jo Lee, speaking"]) == "Jo Lee")
        #expect(ParticipantHints.speaker(in: ["Active speaker: Jo Lee", "Sam is speaking"]) == nil)
        #expect(ParticipantHints.speaker(in: ["Sam", "Mute Sam", "Active speaker view", "Jo is not speaking"]) == nil)
        #expect(ParticipantHints.speaker(in: ["Speaking: You", "Active speaker: Unknown participant"]) == nil)
        #expect(ParticipantHints.speaker(in: ["Speaking: Ada and Jo", "Speaking: Ada\nChat", "Talking: a@test.example"]) == nil)
    }

    @Test func browserAndUnknownTargetsAreRejectedBeforeAnyAccessibilityProbe() {
        #expect(ParticipantHints.supports("us.zoom.xos"))
        #expect(ParticipantHints.supports("com.microsoft.teams2"))
        #expect(!ParticipantHints.supports("com.google.Chrome"))
        #expect(!ParticipantHints.supports("com.apple.Safari"))
        #expect(!ParticipantHints.supports("org.example.application"))
    }
}
