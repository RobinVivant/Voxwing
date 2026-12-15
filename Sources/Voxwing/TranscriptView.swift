import FinchEngine
import SwiftUI

extension Meeting {
    func transcriptLines(matching query: String, speaker: String?) -> [Utterance] {
        let term = query.trimmed
        if term.isEmpty && speaker == nil { return utterances }
        var matchesName: [String: Bool] = [:]
        return utterances.filter { line in
            if let speaker, speaker != line.speaker { return false }
            if term.isEmpty { return true }
            if matchesName[line.speaker] == nil {
                matchesName[line.speaker] = label(line.speaker).localizedStandardContains(term)
            }
            return matchesName[line.speaker] == true || line.text.localizedStandardContains(term)
        }
    }
}

struct TranscriptView: View {
    @Bindable var app: Workspace
    let note: Meeting
    let live: LiveSession?
    @State private var speaker: String?
    @State private var follow = true
    @State private var pointed: UUID?

    var body: some View {
        // Keep filtering outside the scroll reader, which observes playback and live captions.
        let lines = note.transcriptLines(matching: app.findText, speaker: speaker)
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in transcript", text: $app.findText).textFieldStyle(.plain)
                if !app.findText.isEmpty {
                    SmallAction(title: "Clear search", symbol: "xmark.circle.fill") { app.findText = "" }
                }
                if live != nil || app.player.playing {
                    Toggle("Follow", isOn: $follow).toggleStyle(.checkbox)
                }
                if !note.speakers.isEmpty {
                    Picker("Filter speaker", selection: $speaker) {
                        Text("All speakers").tag(String?.none)
                        ForEach(note.speakers) { Text($0.label).tag(Optional($0.id)) }
                    }.labelsHidden().frame(maxWidth: 150)
                    SmallAction(title: "Copy transcript", symbol: "doc.on.doc") { app.copy(note.export(.text)) }
                }
            }.padding(.vertical, 11)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if lines.isEmpty && live == nil {
                            if note.utterances.isEmpty && !note.tracks.isEmpty {
                                ContentUnavailableView {
                                    Label("Your audio is ready", systemImage: "waveform")
                                } description: {
                                    Text("Choose a speech engine or an audio model to create a transcript.")
                                } actions: {
                                    Button("Transcribe…") { app.sheet = .transcribe(note.id) }.buttonStyle(.glassProminent)
                                        .disabled(app.busy[note.id] != nil)
                                }.padding(.top, 40)
                            } else {
                                ContentUnavailableView(note.utterances.isEmpty ? "No transcript" : "No results",
                                                       systemImage: "text.magnifyingglass")
                            }
                        }
                        ForEach(lines) { line in
                            TranscriptLine(app: app, note: note, line: line, focused: pointed == line.id)
                                .id(line.id)
                        }
                        if let live {
                            ForEach(AudioSource.allCases, id: \.self) { source in
                                if let interim = live.interim[source], !interim.isEmpty {
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Image(systemName: source == .microphone ? "mic.fill" : "speaker.wave.2.fill")
                                            .foregroundStyle(.tint)
                                        Text(interim).font(.system(size: 15)).foregroundStyle(.secondary)
                                    }.padding(12)
                                }
                            }
                            if note.utterances.isEmpty && live.interim.isEmpty {
                                Text(live.clips != nil && live.delivering ? "Captions arrive in short batches as you speak."
                                     : live.clips == nil && live.settings.liveCaptions && app.speechStatus == .installed
                                     ? "Waiting for speech…" : "Audio is being saved on this Mac.")
                                    .foregroundStyle(.secondary).padding(10)
                            }
                        }
                        Color.clear.frame(height: 8).id("end")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear { focus(reader) }
                .onChange(of: app.revealLine) { _, _ in focus(reader) }
                .onChange(of: note.utterances.last?.id) { _, _ in
                    if follow && live != nil { reader.scrollTo("end") }
                }
                .onChange(of: live?.interim) { _, _ in if follow { reader.scrollTo("end") } }
                .onChange(of: Int(app.player.time)) { _, t in
                    guard follow, app.player.playing, app.player.meetingID == note.id else { return }
                    if let line = lines.last(where: { $0.start <= Double(t) && Double(t) < $0.end }), line.id != pointed {
                        pointed = line.id
                        withAnimation { reader.scrollTo(line.id, anchor: .center) }
                    }
                }
            }
        }
        .onChange(of: note.speakers) { _, _ in
            if let speaker, note.speaker(speaker) == nil { self.speaker = nil }
        }
    }

    private func focus(_ reader: ScrollViewProxy) {
        if let id = app.revealLine {
            speaker = nil
            app.revealLine = nil
            pointed = id
            Task { @MainActor in
                await Task.yield()
                reader.scrollTo(id, anchor: .center)
            }
        } else if follow && live != nil { reader.scrollTo("end") }
    }
}

private struct TranscriptLine: View {
    let app: Workspace
    let note: Meeting
    let line: Utterance
    let focused: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                SpeakerButton(note: note, id: line.speaker, app: app, compact: true)
                Button(ClockText.time(line.start)) { app.play(note, from: line.start) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(.caption, design: .monospaced))
                    .disabled(note.tracks.isEmpty).help("Play from here")
                if line.overlap { Text("Overlap").foregroundStyle(.orange).font(.caption) }
                if line.edited { Text("Edited").foregroundStyle(.tertiary).font(.caption) }
                Spacer()
                SmallAction(title: "Bookmark", symbol: "bookmark") {
                    app.addBookmark(note.id, at: line.start, text: String(line.text.prefix(60)))
                }
                SmallAction(title: "Edit words or speaker", symbol: "pencil") { app.sheet = .editLine(note.id, line.id) }
                    .disabled(app.busy[note.id] != nil || note.state == .recording)
            }
            Text(line.text).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 10).padding(.horizontal, 12)
        .background(focused ? Color.accentColor.opacity(0.10) : hovering ? Color.primary.opacity(0.035) : .clear,
                    in: .rect(cornerRadius: 12))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy") { app.copy(line.text) }
            Button("Edit…") { app.sheet = .editLine(note.id, line.id) }
                .disabled(app.busy[note.id] != nil || note.state == .recording)
            Button("Add to my notes") {
                app.change(note.id) { note in
                    if !note.notes.isEmpty { note.notes += "\n" }
                    note.notes += "[\(ClockText.time(line.start))] \(note.label(line.speaker)): \(line.text)"
                }
            }
        }
    }
}
