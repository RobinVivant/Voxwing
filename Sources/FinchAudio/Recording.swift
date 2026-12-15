import AVFoundation
import Foundation
import Synchronization

public enum AudioTarget: Hashable, Sendable {
    case application(AudioApplication)
    case systemWide
    case none
}

public enum RecordingEvent: Equatable, Sendable {
    case levels(elapsed: Double, microphone: Float, system: Float)
    case transcript(SpeechSegment)
    case warning(String)
    /// Recording has been interrupted. Call stop() to retrieve the recoverable tracks.
    case failed(String)
}

public struct RecordingResult: Sendable, Equatable {
    public let files: [AudioSource: URL]
    public let duration: Double
    public let warnings: [String]
}

public enum AudioPermissions {
    public static var microphone: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestMicrophone() async -> Bool {
        switch microphone {
        case .authorized: return true
        case .notDetermined:
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else { return false }
            return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}

enum RecordingError: LocalizedError {
    case alreadyUsed, noSource, microphoneDenied, lowDisk, cannotExcludeSelf
    case unavailable(AudioSource, String)
    case appUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .alreadyUsed:
            "This recording session was already used. Start a new recording."
        case .noSource:
            "Select a microphone, an app, or system audio to record."
        case .microphoneDenied:
            "Allow microphone access in System Settings > Privacy & Security > Microphone, then try again."
        case .lowDisk:
            "Recording needs at least 100 MB of free space. Free up disk space and try again."
        case .cannotExcludeSelf:
            "The recorder could not exclude its own audio. Choose a specific app or restart the recorder."
        case .unavailable(.system, let reason):
            "System audio is unavailable. \(reason) Check System Settings > Privacy & Security > Screen & System Audio Recording, then reopen the app."
        case .unavailable(.microphone, let reason):
            "The microphone is unavailable. \(reason) Check the input in System Settings > Sound and the microphone permission in Privacy & Security."
        case .appUnavailable(let app):
            "\(app) has no available audio process. Open the app and start playback before recording it."
        }
    }
}

/// One stream per recording. The recorder and each speech analyzer can report warnings.
final class RecordingEvents: Sendable {
    private let messages = Mutex<[String]>([])
    let (stream, continuation) = AsyncStream<RecordingEvent>.makeStream()
    var warnings: [String] { messages.withLock { $0 } }

    func emit(_ event: RecordingEvent) {
        switch event {
        case .warning(let message), .failed(let message):
            let added = messages.withLock { log in
                guard !log.contains(message) else { return false }
                log.append(message)
                return true
            }
            if !added, case .warning = event { return }
        case .levels, .transcript: break
        }
        continuation.yield(event)
    }
}
