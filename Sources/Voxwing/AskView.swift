import FinchEngine
import SwiftUI

struct AskView: View {
    let app: Workspace
    let note: Meeting?
    @State private var choices: Set<UUID> = []
    @State private var input = ""
    @State private var writer: Writer = .extracts
    @State private var notes = false
    @State private var showMeetings = false
    @State private var confirm = false
    @State private var initialized = false
    @State private var pending: [Meeting] = []
    private var id: UUID { note?.id ?? app.libraryChat }
    private var available: [Meeting] {
        app.meetings.filter { $0.state != .recording && (writer.isLocal || !$0.localOnly) }
    }
    private var selection: [Meeting] {
        if let note { return note.state == .recording ? [] : [note] }
        return available.filter { choices.contains($0.id) }
    }
    private var questions: [String] {
        if writer == .extracts {
            if note?.origin == .sample { return ["Next steps", "Release date", "Who will test the build?"] }
            return ["Next steps", "Decisions", "Open questions"]
        }
        if note == nil { return ["Which decisions changed?", "What is still open?", "Prepare my next check-in."] }
        return ["What did we decide?", "What did I agree to do?", "Draft a follow-up email."]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if note == nil { Text("Ask Voxwing").font(.largeTitle.bold()) }
            HStack(spacing: 10) {
                if note == nil {
                    Button(selection.isEmpty ? "Select meetings" : "\(selection.count) selected", systemImage: "square.stack") {
                        showMeetings.toggle()
                    }.popover(isPresented: $showMeetings, arrowEdge: .bottom) {
                        meetingPicker
                    }
                }
                ProviderPicker(writer: $writer, localOnly: note?.localOnly == true).labelsHidden().frame(maxWidth: 200)
                if writer != .extracts { Toggle("Include notes", isOn: $notes).toggleStyle(.checkbox) }
                Spacer()
                if !(app.answers[id] ?? []).isEmpty {
                    SmallAction(title: "Clear answers", symbol: "trash") { app.answers[id] = nil }
                }
                SmallAction(title: "Provider settings", symbol: "gearshape") { app.sheet = .settings(.intelligence) }
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if (app.answers[id] ?? []).isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: writer == .extracts ? "text.magnifyingglass" : "sparkles")
                                    .font(.system(size: 30)).foregroundStyle(Wing.brand)
                                Text(writer == .extracts ? "Find the exact words" : "Ask about the conversation").font(.title2.bold())
                                Text(writer == .extracts
                                     ? "Search for related transcript passages, or choose a model above for written answers."
                                     : "Answers use the selected meeting records. Check the timestamps before relying on them.")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                FlowLayout {
                                    ForEach(questions, id: \.self) { text in
                                        Button(text) { input = text }.buttonStyle(.glass)
                                    }
                                }
                            }.padding(.vertical, 16)
                        }
                        ForEach(app.answers[id] ?? []) { answer in
                            SectionSurface {
                                Text(answer.question).font(.headline).textSelection(.enabled)
                                AnswerText(app: app, answer: answer).lineSpacing(3)
                                FlowLayout {
                                    ForEach(Array(answer.references.enumerated()), id: \.element) { index, ref in
                                        if let source = app.meeting(ref) {
                                            Button("M\(index + 1) · \(String(source.title.prefix(30)))") {
                                                app.show(ref, tab: .transcript)
                                            }.buttonStyle(.link).font(.callout)
                                        }
                                    }
                                }
                                HStack {
                                    Text(answer.author).foregroundStyle(.secondary).font(.caption)
                                    Spacer()
                                    SmallAction(title: "Copy answer", symbol: "doc.on.doc") { app.copy(answer.response) }
                                }
                            }.id(answer.id)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
                }.onChange(of: app.answers[id]?.last?.id) { _, item in
                    if let item { withAnimation { reader.scrollTo(item, anchor: .bottom) } }
                }
            }
            if let status = app.busy[id], note == nil { JobStatus(app: app, id: id, text: status) }
            HStack(alignment: .bottom, spacing: 10) {
                TextField(writer == .extracts ? "Search the transcript…" : "Ask a question…", text: $input, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).padding(.vertical, 6)
                    .onSubmit { submit() }
                Button("Ask", systemImage: "arrow.up") { submit() }
                    .labelStyle(.iconOnly).buttonStyle(.glassProminent).buttonBorderShape(.circle)
                    .disabled(!canAsk).keyboardShortcut(.return, modifiers: .command)
            }
            .padding(10).padding(.leading, 6)
            .background(.background.secondary, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
            Text(note?.state == .recording ? "Questions are available once the recording finishes." :
                 writer.isLocal ? "Local processing · Answers stay in this session." : "Cloud processing · You’ll confirm before sending. Private meetings are excluded.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, note == nil ? 32 : 0).padding(.vertical, note == nil ? 26 : 14)
        .frame(maxWidth: 880)
        .onAppear {
            if !initialized {
                writer = AnalysisChoice(app.preferences, for: note).writer
                if note == nil { choices = Set(available.filter { !$0.archived }.prefix(3).map(\.id)) }
                initialized = true
            }
        }
        .confirmationDialog("Send your question and \(pending.count) meeting(s) to \(writer.title)?",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("Send to \(writer.title)") { send(pending) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This includes meeting titles, dates, summaries, speaker names, transcripts" + (notes ? " and your notes." : ".")
                 + " No audio is sent. Provider terms and costs apply.")
        }
    }

    private var meetingPicker: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Choose meetings").font(.headline)
                Spacer()
                Button("All recent") { choices = Set(available.filter { !$0.archived }.map(\.id)) }.buttonStyle(.link)
                Button("None") { choices.removeAll() }.buttonStyle(.link)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(available) { record in
                        Toggle(isOn: Binding(get: { choices.contains(record.id) }, set: { enabled in
                            if enabled { choices.insert(record.id) } else { choices.remove(record.id) }
                        })) {
                            HStack {
                                Text(record.title).lineLimit(1)
                                Spacer()
                                Text(record.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if available.isEmpty { Text("No eligible meetings").foregroundStyle(.secondary) }
                }
            }
            Button("Done") { showMeetings = false }.frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(16).frame(width: 350, height: 320)
    }

    private var canAsk: Bool {
        !input.trimmed.isEmpty && !selection.isEmpty && input.count <= 1200 && app.busy[id] == nil
            && (writer.isLocal || note?.localOnly != true) && (!app.demo || writer == .extracts)
    }

    private func submit() {
        guard canAsk else { return }
        if writer.isLocal { send(selection) }
        else { pending = selection; confirm = true }
    }

    private func send(_ records: [Meeting]) {
        app.ask(input, id: id, about: records, with: writer, notes: notes)
        input = ""
        pending = []
    }
}

private struct AnswerText: View {
    let app: Workspace
    let answer: Answer

    private var attributed: AttributedString {
        let value = answer.response
        var result = AttributedString()
        var start = value.startIndex
        for token in value.matches(of: /\[M[0-9]+ [0-9]+:[0-9]{2}(?::[0-9]{2})?\]/) {
            guard let source = answer.sources[String(token.0)] else { continue }
            result += AttributedString(String(value[start..<token.range.lowerBound]))
            var link = AttributedString(String(token.0))
            link.link = URL(string: "voxwing-line://" + source.line.uuidString)
            result += link
            start = token.range.upperBound
        }
        result += AttributedString(String(value[start...]))
        return result
    }

    private func reveal(_ source: Answer.Source) {
        guard let record = app.meeting(source.meeting),
              let line = record.utterances.first(where: { $0.id == source.line }) else { return }
        app.goToLine(line, in: record)
    }

    @ViewBuilder var body: some View {
        if answer.sources.isEmpty {
            Text(answer.response).textSelection(.enabled)
        } else {
            Text(attributed).fixedSize(horizontal: false, vertical: true)
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == "voxwing-line", let host = url.host, let id = UUID(uuidString: host),
                          let source = answer.sources.values.first(where: { $0.line == id }) else { return .discarded }
                    reveal(source)
                    return .handled
                })
                .accessibilityRepresentation {
                    VStack {
                        Text(answer.response)
                        ForEach(answer.sources.keys.sorted(), id: \.self) { label in
                            if let source = answer.sources[label] {
                                Button("Show transcript \(label)") { reveal(source) }
                            }
                        }
                    }.accessibilityElement(children: .contain)
                }
        }
    }
}

struct ProviderPicker: View {
    @Binding var writer: Writer
    var localOnly = false
    var audio = false
    var body: some View {
        Picker("Provider", selection: $writer) {
            ForEach(Writer.allCases.filter { $0.isLocal && (!audio || $0.supportsAudio) }) {
                Label($0.title, systemImage: $0.symbol).tag($0)
            }
            if !localOnly {
                Divider()
                ForEach(Writer.allCases.filter { !$0.isLocal && (!audio || $0.supportsAudio) }) {
                    Label($0.title, systemImage: $0.symbol).tag($0)
                }
            }
        }
    }
}
