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
    private static let room = "#room"
    private static let system = "#mac"

    init(app: Workspace) {
        self.app = app
        _source = State(initialValue: app.pendingApp?.id ?? Self.room)
        _event = State(initialValue: app.pendingCalendar)
        _title = State(initialValue: app.pendingCalendar?.title ?? "")
    }

    private var chosen: AudioApplication? { app.applications.first { $0.id == source } }
    private var canStart: Bool {
        consent && (source == Self.room || source == Self.system || chosen != nil) && app.session == nil
    }
    private var sourceInfo: String {
        if source == Self.room { return "Only the default microphone will be recorded." }
        if source == Self.system { return "This captures all other Mac audio, including notifications and other conversations." }
        if chosen == nil { return "The selected app is no longer available. Start audio in the app or choose another source." }
        return "Voxwing will capture the whole app, including other tabs playing audio."
    }

    var body: some View {
        EditorSheet(title: "New recording", icon: "record.circle", action: "Start recording",
                    enabled: canStart, width: 504, commit: start) {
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
                Label(app.preferences.liveCaptions && app.speechStatus == .installed
                      ? "Live captions · \(app.preferences.locale)" : "Record now and transcribe afterward", systemImage: "waveform")
                Toggle("Private meeting", isOn: $local).toggleStyle(.checkbox)
                Text("Private meetings block cloud processing and agent access. No recording is sent to a cloud provider automatically.")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Everyone has agreed to be recorded.", isOn: $consent).toggleStyle(.checkbox).fontWeight(.medium)
        }
        .onDisappear { app.pendingCalendar = nil; app.pendingApp = nil }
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
                           && chosen?.hasInput == true && chosen?.hasOutput == true)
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
