import CoreAudio
import Testing
@testable import FinchAudio

struct TapSelectionTests {
    @Test func selectedAppCannotFallBackToWiderCapture() throws {
        let picked = AudioApplication(bundleID: "com.example.chat", name: "Chat", hasInput: true, hasOutput: true)
        var current = picked
        current.processIDs = [80, 81]
        var music = AudioApplication(bundleID: "com.example.music", name: "Music", hasInput: false, hasOutput: true)
        music.processIDs = [82]
        let selection = try TapSelection(target: .application(picked), apps: [current, music],
                                         ownID: 99, ownBundleID: "com.example.recorder")
        let config = selection.configuration()
        #expect(config.processes == [80, 81])
        #expect(config.isExclusive == false)
        #expect(config.isPrivate)
        #expect(!config.isProcessRestoreEnabled)
        #expect(config.isMono && config.isMixdown)
        #expect(config.muteBehavior == .unmuted)
        #expect(throws: (any Error).self) {
            try TapSelection(target: .application(picked), apps: [music], ownID: 99, ownBundleID: nil)
        }
    }

    @Test func systemCaptureExcludesSelf() throws {
        let selection = try TapSelection(target: .systemWide, apps: [], ownID: 99, ownBundleID: "com.example.recorder")
        let config = selection.configuration()
        #expect(config.isExclusive)
        #expect(config.processes == [99])
        #expect(config.bundleIDs == ["com.example.recorder"])
        #expect(throws: (any Error).self) {
            try TapSelection(target: .systemWide, apps: [], ownID: nil, ownBundleID: nil)
        }
    }

    @Test func aggregateStartsWithoutWaitingForPlaybackAndCannotOpenTheMic() throws {
        let config = SystemTap.aggregateConfiguration(tapUID: "test-tap")
        #expect(config[kAudioAggregateDeviceIsPrivateKey] as? Bool == true)
        #expect(config[kAudioAggregateDeviceTapAutoStartKey] as? Bool == false)
        #expect(config[kAudioAggregateDeviceSubDeviceListKey] == nil)
        let taps = try #require(config[kAudioAggregateDeviceTapListKey] as? [[String: Any]])
        #expect(taps.count == 1)
        #expect(taps.first?[kAudioSubTapUIDKey] as? String == "test-tap")
    }
}
