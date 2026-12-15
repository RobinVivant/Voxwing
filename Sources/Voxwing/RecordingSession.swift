import AVFoundation
import AppKit
import FinchEngine
import Observation

@MainActor @Observable
final class LiveSession {
    enum Phase { case starting, recording, paused, stopping }
    let id: UUID
    let app: AudioApplication?
    let microphone: Bool
    let room: Bool
    let recorder = MeetingRecorder()
    var phase: Phase = .starting
    var micMuted = false
    var elapsed: Double = 0
    var micLevel: Float = 0
    var callLevel: Float = 0
    var interim: [AudioSource: String] = [:]
    var speakerIDs: [AudioSource: String] = [:]
    var cues: [SpeakerCue] = []
    var followsCall = false
    @ObservationIgnored var listener: Task<Void, Never>?
    @ObservationIgnored var ending: Task<Void, Never>?

    init(id: UUID, app: AudioApplication?, microphone: Bool, room: Bool) {
        self.id = id
        self.app = app
        self.microphone = microphone
        self.room = room
    }

    var canControl: Bool { phase == .recording || phase == .paused }
    var status: String {
        switch phase {
        case .starting: "Connecting…"
        case .recording: "Recording"
        case .paused: "Paused"
        case .stopping: "Saving…"
        }
    }
}

extension Workspace {
    func setupRecording(app: AudioApplication? = nil, event: CalendarMeeting? = nil) {
        if let session { show(session.id, tab: .transcript); activate(); return }
        if demo { notify("Recording is disabled in the demo library."); return }
        pendingCalendar = event ?? events.first { $0.start <= .now && $0.end > .now }
        pendingApp = app ?? applications.first { $0.hasInput && $0.hasOutput && $0.isCallApp }
        panels.dismissPrompt()
        present(.capture)
    }

    func startRecording(target: AudioTarget, microphone: Bool, title: String, event: CalendarMeeting?,
                        localOnly: Bool, followCall: Bool) {
        guard let vault, !demo, session == nil, !screenLocked else { return }
        var application: AudioApplication?
        if case .application(let app) = target { application = app }
        let room = target == .none
        let now = Date()
        let fallback = (room ? "Conversation" : "Meeting") + " · " + now.formatted(date: .abbreviated, time: .shortened)
        var record = Meeting(title: title.nonEmpty ?? event?.title ?? fallback, origin: room ? .room : .call,
                             appName: application?.name ?? (room ? "In person" : "Mac audio"), startedAt: now)
        record.calendarTitle = event?.title
        record.invitees = event?.names ?? []
        record.state = .recording
        record.localOnly = localOnly
        guard insert(record) else { return }
        let id = record.id
        let live = LiveSession(id: id, app: application, microphone: microphone, room: room)
        live.followsCall = followCall
        session = live
        player.close()
        if let application, followCall { detector.follow(application) }
        panels.dismissPrompt()
        let speech = preferences.liveCaptions && speechStatus == .installed ? preferences.speech : nil
        show(id, tab: .transcript)
        live.listener = Task { [weak self, weak live, recorder = live.recorder] in
            for await event in recorder.events {
                guard let self, let live, self.session === live else { return }
                self.receive(event, in: live)
            }
        }
        Task {
            do {
                try await live.recorder.start(folder: vault.directory(for: id), target: target,
                                              microphone: microphone, speech: speech)
                guard session === live, live.phase == .starting else { return }
                live.phase = .recording
                if preferences.floatingControls { panels.showControls(self, live: live) }
            } catch {
                guard session === live, live.phase == .starting else { return }
                session = nil
                await live.listener?.value
                if let note = meeting(id), note.notes.isEmpty, note.utterances.isEmpty,
                   !AudioTrack.allCases.contains(where: { FileManager.default.fileExists(atPath: vault.audio($0, for: id).path) }) {
                    destroy(.note(id))
                } else {
                    change(id) { $0.state = .interrupted; $0.warn(error.localizedDescription) }
                }
                report(error)
                activate()
            }
        }
    }

    private func receive(_ event: RecordingEvent, in live: LiveSession) {
        switch event {
        case .levels(let elapsed, let microphone, let system):
            live.elapsed = elapsed
            live.micLevel = microphone
            live.callLevel = system
        case .transcript(let line):
            if !line.isFinal {
                live.interim[line.source] = line.text
                return
            }
            live.interim[line.source] = nil
            guard !line.text.trimmed.isEmpty else { return }
            change(live.id, delayed: true) { note in
                let mic = line.source == .microphone
                let speaker = live.speakerIDs[line.source] ?? note.addSpeaker(isMe: mic && !live.room)
                live.speakerIDs[line.source] = speaker
                let item = Utterance(speaker: speaker, start: line.start, end: line.end,
                                     text: line.text, track: mic ? .microphone : .system)
                let index = note.utterances.lastIndex { $0.start <= item.start }.map { $0 + 1 } ?? 0
                note.utterances.insert(item, at: index)
                note.duration = live.elapsed
            }
        case .warning(let message):
            change(live.id) { $0.warn(message) }
        case .failed(let reason):
            change(live.id) { $0.warn(reason) }
            stopRecording()
            notice = Notice(message: reason)
        }
    }

    func pauseRecording() {
        guard let live = session, live.canControl else { return }
        let pause = live.phase == .recording
        live.phase = pause ? .paused : .recording
        Task { await live.recorder.setPaused(pause) }
    }

    func muteRecording() {
        guard let live = session, live.canControl, live.microphone else { return }
        live.micMuted.toggle()
        Task { [muted = live.micMuted] in await live.recorder.setMicrophoneMuted(muted) }
    }

    func bookmarkRecent() {
        guard let live = session, live.canControl else { return }
        addBookmark(live.id, at: max(0, live.elapsed - 30))
    }

    func stopRecording(analyze: Bool = true) {
        guard let live = session, live.ending == nil else { return }
        let wasStarting = live.phase == .starting
        live.phase = .stopping
        panels.hideControls()
        live.ending = Task {
            let result = await live.recorder.stop()
            await live.listener?.value
            guard session === live else { return }
            let id = live.id
            let files = AudioTrack.allCases.filter { track in
                guard let source = AudioSource(rawValue: track.rawValue) else { return false }
                return result.files[source] != nil
            }
            if wasStarting && files.isEmpty, let placeholder = meeting(id), placeholder.notes.isEmpty,
               placeholder.bookmarks.isEmpty, placeholder.utterances.isEmpty, placeholder.tags.isEmpty,
               !placeholder.pinned, placeholder.recap.isEmpty, placeholder.warnings.isEmpty,
               let vault, !AudioTrack.allCases.contains(where: { FileManager.default.fileExists(atPath: vault.audio($0, for: id).path) }) {
                session = nil
                destroy(.note(id))
                return
            }
            change(id) { note in
                note.duration = max(result.duration, live.elapsed)
                note.tracks = files
                for warning in result.warnings { note.warn(warning) }
                note.state = analyze && !files.isEmpty ? .ready : .interrupted
                if !analyze { note.warn("Your recording is saved. Transcribe it to finish processing.") }
            }
            session = nil
            if selectedID == id { tab = .summary }
            if analyze {
                run(id, "Finalizing the recording") { [self] in
                    try await finishLocally(id, cues: live.cues)
                }
            }
        }
    }

    func prepareForSleep() {
        server.disconnectClients()
        panels.dismissPrompt()
        if session != nil { stopRecording() }
        player.pause()
    }
}
