import FinchEngine
import SwiftUI

struct SpeakerSheet: View {
    let app: Workspace
    let note: Meeting
    let speaker: Speaker
    @State private var name: String
    @State private var remember = false
    @State private var merge: String?
    @State private var playing = false
    @State private var confirming = false
    private var sample: Utterance? {
        note.utterances.filter { $0.speaker == speaker.id && !$0.overlap }
            .max { min(10, $0.end - $0.start) < min(10, $1.end - $1.start) }
    }
    private var vector: [Float]? { app.vectors[note.id]?[speaker.id] }

    init(app: Workspace, note: Meeting, speaker: Speaker) {
        self.app = app
        self.note = note
        self.speaker = speaker
        _name = State(initialValue: speaker.name)
    }

    var body: some View {
        EditorSheet(title: speaker.label, icon: "person.crop.circle", action: merge == nil ? "Save" : "Merge…",
                    enabled: merge != nil || !remember || !name.trimmed.isEmpty, commit: submit) {
            if let sample {
                HStack(alignment: .top, spacing: 10) {
                    if !note.tracks.isEmpty {
                        Button(playing && app.player.playing ? "Pause" : "Listen",
                               systemImage: playing && app.player.playing ? "pause.fill" : "play.fill") {
                            if playing && app.player.playing { app.player.pause(); playing = false }
                            else { app.play(note, from: sample.start, for: min(12, max(2, sample.end - sample.start))); playing = true }
                        }.labelStyle(.iconOnly).buttonStyle(.glassProminent).buttonBorderShape(.circle)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("“" + sample.text + "”").lineLimit(4).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        Text(ClockText.time(sample.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(Wing.color(speaker).opacity(0.09), in: .rect(cornerRadius: 12))
            }
            if merge == nil {
                if let guess = speaker.suggestedName {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Could this be \(guess)?").font(.headline)
                            if let reason = speaker.suggestionReason {
                                Text(reason).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        Button("Use name") { name = guess }.buttonStyle(.glass)
                    }
                }
                TextField(speaker.isMe ? "You" : "Speaker name", text: $name).textFieldStyle(.roundedBorder)
                    .controlSize(.large).accessibilityLabel("Speaker name")
                if !note.invitees.isEmpty || !app.knownVoices.isEmpty {
                    Menu("Choose a name") {
                        ForEach(Array(Set(note.invitees + app.knownVoices.map(\.name))).sorted(), id: \.self) { person in
                            Button(person) { name = person }
                        }
                    }.fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    if vector != nil && !app.voiceStorageError {
                        Toggle("Remember this voice on this Mac", isOn: $remember).toggleStyle(.checkbox)
                        Text("With permission, save a voice profile to suggest this name in future meetings. You can forget it in Settings.")
                    } else {
                        Text("This name updates the transcript, summary and tasks in this meeting. To remember a voice, use speaker separation on audio with enough solo speech.")
                    }
                }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if note.speakers.count > 1 {
                Divider()
                Picker("Same person as", selection: $merge) {
                    Text("Keep separate").tag(String?.none)
                    ForEach(note.speakers.filter { $0.id != speaker.id }) { person in
                        Text(person.label).tag(Optional(person.id))
                    }
                }
            }
        }
        .onDisappear { if playing { app.player.pause() } }
        .confirmationDialog("Combine these speakers throughout this meeting?", isPresented: $confirming, titleVisibility: .visible) {
            if let merge {
                Button("Merge into \(note.label(merge))", role: .destructive) {
                    app.change(note.id) { $0.mergeSpeaker(speaker.id, into: merge) }
                    app.vectors[note.id]?[speaker.id] = nil
                    app.sheet = nil
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func submit() {
        if merge != nil { confirming = true; return }
        if remember, let vector {
            do { try app.enroll(name: String(name.prefix(120)), vector: vector) }
            catch { app.report(error); return }
        }
        app.change(note.id) { $0.rename(speaker.id, to: name) }
        app.sheet = nil
    }
}

struct LineSheet: View {
    let app: Workspace
    let note: Meeting
    let phrase: Utterance
    @State private var text: String
    @State private var speaker: String
    @State private var newName = ""

    init(app: Workspace, note: Meeting, phrase: Utterance) {
        self.app = app
        self.note = note
        self.phrase = phrase
        _text = State(initialValue: phrase.text)
        _speaker = State(initialValue: phrase.speaker)
    }

    var body: some View {
        EditorSheet(title: "Edit transcript · " + ClockText.time(phrase.start), icon: "quote.bubble",
                    enabled: !text.trimmed.isEmpty, commit: save) {
            Picker("Speaker", selection: $speaker) {
                ForEach(note.speakers) { Text($0.label).tag($0.id) }
                Divider()
                Text("New speaker…").tag("")
            }
            if speaker.isEmpty { TextField("Name (optional)", text: $newName).textFieldStyle(.roundedBorder) }
            EditorBox(text: $text, hint: "What was said?", height: 134)
            Text("Changing the speaker will also update tasks assigned from this line. Regenerate the summary to revise its wording.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        app.change(note.id) { note in
            guard let index = note.utterances.firstIndex(where: { $0.id == phrase.id }) else { return }
            if speaker != phrase.speaker {
                let id = speaker.isEmpty ? note.addSpeaker(name: String(newName.prefix(120))) : speaker
                note.reassign(phrase.id, to: id)
            }
            note.utterances[index].text = text.trimmed
            note.utterances[index].edited = true
        }
        if speaker != phrase.speaker {
            app.vectors[note.id]?[phrase.speaker] = nil
            app.vectors[note.id]?[speaker] = nil
        }
        app.sheet = nil
    }
}
