import FinchEngine
import SwiftUI

struct SheetView: View {
    let app: Workspace
    let item: Presentation

    @ViewBuilder var body: some View {
        switch item {
        case .settings(let page): SettingsPanel(app: app, page: page)
        case .paste: PasteSheet(app: app)
        case .capture: CaptureSheet(app: app)
        case .speaker(let id, let who):
            if let note = app.meeting(id), let speaker = note.speaker(who) {
                SpeakerSheet(app: app, note: note, speaker: speaker)
            } else { missing }
        case .editLine(let id, let line):
            if let note = app.meeting(id), let phrase = note.utterances.first(where: { $0.id == line }) {
                LineSheet(app: app, note: note, phrase: phrase)
            } else { missing }
        case .organize(let id):
            if let note = app.meeting(id) { OrganizeSheet(app: app, note: note) } else { missing }
        case .editItem(let id, let item):
            if let note = app.meeting(id) { ItemSheet(app: app, note: note, itemID: item) } else { missing }
        case .editRecap(let id):
            if let note = app.meeting(id) { OverviewSheet(app: app, note: note) } else { missing }
        case .recap(let id):
            if let note = app.meeting(id) { AnalysisSheet(app: app, note: note, transcribe: false) } else { missing }
        case .transcribe(let id):
            if let note = app.meeting(id) { AnalysisSheet(app: app, note: note, transcribe: true) } else { missing }
        }
    }

    private var missing: some View {
        VStack {
            Text("This item is no longer available.")
            Button("Close") { app.sheet = nil }
        }.padding(24)
    }
}

struct EditorSheet<Content: View>: View {
    let title: String
    let icon: String
    var action = "Save"
    var enabled = true
    var width: CGFloat = 490
    var commit: () -> Void
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Label(title, systemImage: icon).font(.title2.weight(.semibold))
            content()
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                Button(action, action: commit).buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(!enabled)
            }.controlSize(.large)
        }.padding(24).frame(width: width)
    }
}

struct EditorBox: View {
    @Binding var text: String
    let hint: String
    var height: CGFloat = 112
    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty { Text(hint).foregroundStyle(.tertiary).padding(.leading, 5) }
            TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).accessibilityLabel(hint)
        }
        .padding(9).frame(height: height)
        .background(.background, in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(.quaternary))
    }
}

private struct PasteSheet: View {
    let app: Workspace
    @State private var title = ""
    @State private var text = ""
    @State private var format = "txt"

    var body: some View {
        EditorSheet(title: "Paste a transcript", icon: "doc.on.clipboard", action: "Import",
                    enabled: !text.trimmed.isEmpty, width: 540, commit: save) {
            TextField("Meeting title", text: $title).textFieldStyle(.roundedBorder)
            Picker("Format", selection: $format) {
                Text("Plain text").tag("txt")
                Text("WebVTT").tag("vtt")
                Text("SubRip").tag("srt")
            }.pickerStyle(.segmented).labelsHidden()
            EditorBox(text: $text, hint: "Maya: I’ll send the build tomorrow.\nJules: Great, I’ll test it.", height: 224)
            Text("Use one line per speaker. Plain text also accepts timestamps like [02:15].").foregroundStyle(.secondary)
        }
    }

    private func save() {
        do {
            try app.importText(text, title: title, type: format)
            app.sheet = nil
        } catch { app.report(error) }
    }
}

private struct CaptureSheet: View {
    let app: Workspace
    @State private var source: String
    @State private var mic = true
    @State private var title: String
    @State private var event: CalendarMeeting?
    @State private var consent = false
    @State private var local = false
    @State private var choice: CaptureChoice
    private static let room = "#room"
    private static let system = "#mac"

    init(app: Workspace) {
        self.app = app
        _source = State(initialValue: app.pendingApp?.id ?? Self.room)
        _event = State(initialValue: app.pendingCalendar)
        _title = State(initialValue: app.pendingCalendar?.title ?? "")
        _choice = State(initialValue: CaptureChoice(writer: app.preferences.writer.supportsAudio ? app.preferences.writer : .codex))
    }

    private var chosen: AudioApplication? { app.applications.first { $0.id == source } }
    private var endpoint: Endpoint { app.preferences.endpoints[choice.writer.rawValue] ?? choice.writer.defaultSettings }
    private var speechReady: Bool { app.preferences.parakeet ? app.installed.contains(.parakeet) : app.speechStatus == .installed }
    private var canStart: Bool {
        guard consent, (source == Self.room || source == Self.system || chosen != nil), app.session == nil else { return false }
        if choice.mode == .device { return true }
        if choice.mode != .recap && endpoint.transcriptionModel.nonEmpty == nil { return false }
        guard choice.writer.isLocal || (!local && choice.confirmed), endpoint.model.nonEmpty != nil,
              !choice.writer.editableEndpoint || endpoint.baseURL.nonEmpty != nil else { return false }
        return choice.mode != .recap || speechReady
    }
    private var sourceInfo: String {
        if source == Self.room { return "Only the default microphone will be recorded." }
        if source == Self.system { return "This captures all other Mac audio, including notifications and other conversations." }
        if chosen == nil { return "The selected app is no longer available. Start audio in the app or choose another source." }
        return "Voxwing will capture the whole app, including other tabs playing audio."
    }

    var body: some View {
        EditorSheet(title: "New recording", icon: "record.circle", action: "Start recording",
                    enabled: canStart, width: 534, commit: start) {
            TextField("Meeting title (optional)", text: $title).textFieldStyle(.roundedBorder).controlSize(.large)
            if !app.events.isEmpty {
                Picker("Calendar", selection: $event) {
                    Text("No event").tag(CalendarMeeting?.none)
                    ForEach(app.events) { e in Text(e.title).tag(Optional(e)) }
                }.onChange(of: event) { before, after in
                    if title.isEmpty || title == before?.title { title = after?.title ?? "" }
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                Picker("Source", selection: $source) {
                    Label("In person · microphone only", systemImage: "mic").tag(Self.room)
                    Label("All Mac audio", systemImage: "speaker.wave.2").tag(Self.system)
                    if !app.applications.isEmpty {
                        Divider()
                        ForEach(app.applications) { audio in
                            Text(audio.name + (audio.hasOutput ? " · playing" : "")).tag(audio.id)
                        }
                    }
                    if chosen == nil && source != Self.room && source != Self.system {
                        Text("Unavailable app").tag(source)
                    }
                }
                Text(sourceInfo).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if source != Self.room {
                    Toggle("Also record my microphone", isOn: $mic).toggleStyle(.checkbox)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Picker("Processing", selection: $choice.mode) {
                        ForEach(CaptureMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Private", isOn: $local).toggleStyle(.checkbox)
                        .help("Block cloud requests and agent access for this meeting.")
                }
                if choice.mode == .device {
                    let live = app.preferences.liveCaptions && app.speechStatus == .installed
                    Label(live ? "Live captions · \(app.preferences.locale)"
                          : speechReady ? "Transcribe locally after recording" : "Save audio and choose an engine later",
                          systemImage: live ? "waveform" : "lock.shield")
                    Text("No cloud requests. Private meetings also block later cloud processing and agent access.")
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                } else {
                    processing
                }
            }
            Toggle("Everyone has agreed to be recorded.", isOn: $consent).toggleStyle(.checkbox).fontWeight(.medium)
        }
        .onChange(of: local) { _, flag in
            if flag && !choice.writer.isLocal { choice.writer = .localCompatible; choice.mode = .device }
            choice.confirmed = false
        }
        .onChange(of: choice.mode) { _, _ in choice.confirmed = false; choice.refine = false }
        .onChange(of: choice.writer) { _, _ in choice.confirmed = false }
        .onChange(of: choice.refine) { _, _ in choice.confirmed = false }
        .onChange(of: source) { _, _ in consent = false; choice.confirmed = false }
        .onChange(of: mic) { _, _ in choice.confirmed = false }
        .onDisappear { app.pendingCalendar = nil; app.pendingApp = nil }
    }

    @ViewBuilder private var processing: some View {
        HStack {
            ProviderPicker(writer: $choice.writer, localOnly: local, audio: true)
            Text(endpoint.model.nonEmpty ?? "No model selected").font(.system(.caption, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).help(endpoint.model)
            Button("Set up…") { app.sheet = .settings(.intelligence) }.buttonStyle(.link)
        }
        if choice.writer.editableEndpoint { Text(endpoint.baseURL).font(.caption).lineLimit(2) }
        if choice.mode != .recap, let speech = endpoint.speech {
            Text("Speech model · " + (speech.model.nonEmpty ?? "Choose a model in Settings"))
                .font(.caption).lineLimit(1).truncationMode(.middle)
        }
        if choice.mode == .live {
            Toggle("Send the tracks again after recording to refine speech and speakers", isOn: $choice.refine)
                .toggleStyle(.checkbox).fixedSize(horizontal: false, vertical: true)
        }
        if choice.mode == .recap && !speechReady {
            Text("No local speech engine is ready. Choose audio processing or enable speech in Settings.")
                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        let payload = switch choice.mode {
        case .live: "Short audio clips from each track as you speak, then the transcript for a recap."
        case .after: "Each recorded track after you stop, then the transcript for a recap."
        case .recap: "Only the transcript after you stop. Audio stays here."
        case .device: ""
        }
        let terms = choice.writer.isLocal ? "Use a trusted local server." : "Usage limits, retention and charges may apply."
        Text(payload + " " + terms).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !choice.writer.isLocal {
            Toggle("Allow these requests to \(choice.writer.title) for this recording.", isOn: $choice.confirmed)
                .toggleStyle(.checkbox).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func start() {
        guard canStart else { return }
        let target: AudioTarget
        switch source {
        case Self.room: target = .none
        case Self.system: target = .systemWide
        default:
            guard let chosen else { return }
            target = .application(chosen)
        }
        app.sheet = nil
        app.startRecording(target: target, microphone: source == Self.room || mic, title: title, event: event,
                           localOnly: local, followCall: app.preferences.detectMeetings && app.preferences.finishedSetup
                           && chosen?.hasInput == true && chosen?.hasOutput == true, choice: choice)
    }
}

struct OrganizeSheet: View {
    let app: Workspace
    let note: Meeting
    @State private var title: String
    @State private var tags: String
    @State private var local: Bool
    @State private var share: Bool

    init(app: Workspace, note: Meeting) {
        self.app = app
        self.note = note
        _title = State(initialValue: note.title)
        _tags = State(initialValue: note.tags.joined(separator: ", "))
        _local = State(initialValue: note.localOnly)
        _share = State(initialValue: note.shareWithAgents)
    }

    var body: some View {
        EditorSheet(title: "Meeting details", icon: "slider.horizontal.3", enabled: !title.trimmed.isEmpty, commit: save) {
            VStack(alignment: .leading) {
                Text("Title").font(.headline)
                TextField("Meeting title", text: $title).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading) {
                Text("Tags").font(.headline)
                TextField("Separate tags with commas", text: $tags).textFieldStyle(.roundedBorder)
            }
            Toggle("Private meeting", isOn: $local).toggleStyle(.switch).onChange(of: local) { _, flag in if flag { share = false } }
            Text("Block cloud requests and agent access for this meeting. Changing this can stop pending work. It can’t recall data already sent.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Allow local agents to read this meeting", isOn: $share)
                .toggleStyle(.switch).disabled(local || !app.preferences.agentAccess && !share)
            Text(app.preferences.agentAccess
                 ? "When shared, local processes under your account can request this summary, transcript and notes."
                 : "Agent access is off in Settings.").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        let labels = tags.split(separator: ",").compactMap { String($0.prefix(50)).nonEmpty }
        app.setPrivacy(note.id, local: local, share: share)
        app.change(note.id) {
            $0.title = String(title.trimmed.prefix(320))
            $0.tags = Array(Set(labels)).sorted()
        }
        app.sheet = nil
    }
}
