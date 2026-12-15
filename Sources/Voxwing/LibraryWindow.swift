import AppKit
import FinchEngine
import SwiftUI

struct LibraryWindow: View {
    @Bindable var app: Workspace
    @Environment(\.openWindow) private var open

    var body: some View {
        Group {
            if let error = app.launchFailure {
                ContentUnavailableView {
                    Label("Couldn’t open this library", systemImage: "lock.trianglebadge.exclamationmark")
                } description: { Text(error) } actions: {
                    Button("Retry", action: app.bootstrap).buttonStyle(.glassProminent)
                }
            } else {
                NavigationSplitView {
                    LibrarySidebar(app: app)
                        .navigationSplitViewColumnWidth(min: 228, ideal: 268, max: 380)
                } detail: {
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .toolbar { controls }
                        .overlay(alignment: .bottom) {
                            if let text = app.banner { BannerView(text: text).padding(.bottom, 28).transition(.opacity) }
                        }.animation(.easeInOut(duration: 0.18), value: app.banner)
                }
                .navigationSplitViewStyle(.balanced)
                .dropDestination(for: URL.self) { urls, _ in
                    guard urls.allSatisfy(\.isFileURL), app.sheet == nil else { return false }
                    app.importURLs(urls)
                    return true
                }
            }
        }
        .frame(minWidth: 850, minHeight: 610)
        .onAppear {
            let action = open
            app.openWindow = { action(id: "library") }
            app.bootstrap()
            #if DEBUG
            PreviewCapture.run(app)
            #endif
        }
        .sheet(item: $app.sheet) { item in
            SheetView(app: app, item: item)
                .preferredColorScheme(app.preferences.theme.scheme)
                .messages(app, sheet: true)
        }
        .messages(app, sheet: false)
    }

    @ViewBuilder private var detail: some View {
        switch app.destination {
        case .meeting(let id):
            if let note = app.meeting(id) {
                MeetingDetail(app: app, note: note).id(id)
            } else { HomeView(app: app) }
        case .tasks: FollowUps(app: app)
        case .calendar: AgendaView(app: app)
        case .ask: AskView(app: app, note: nil)
        case .library, nil: HomeView(app: app)
        }
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        ToolbarSpacer(.flexible)
        if let note = app.selected {
            ToolbarItemGroup {
                Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.fill" : "pin") {
                    app.change(note.id) { $0.pinned.toggle() }
                }.help(note.pinned ? "Unpin meeting" : "Pin meeting")
                Menu("Share", systemImage: "square.and.arrow.up") {
                    ExportMenu(app: app, note: note)
                }.help("Copy or export")
                Menu("More", systemImage: "ellipsis") {
                    MeetingMenu(app: app, note: note)
                }.help("Meeting actions")
            }
            ToolbarSpacer(.fixed)
        }
        ToolbarItemGroup {
            Menu("New", systemImage: "square.and.pencil") {
                Button("New Note", systemImage: "note.text", action: app.newNote)
                Button("Import Files…", systemImage: "square.and.arrow.down", action: app.importPanel)
                Button("Paste Transcript…", systemImage: "doc.on.clipboard") { app.sheet = .paste }
            }.help("New note or import")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            if let live = app.session {
                Button {
                    app.show(live.id, tab: .transcript)
                } label: {
                    Label(ClockText.time(live.elapsed), systemImage: live.phase == .paused ? "pause.fill" : "record.circle")
                        .monospacedDigit().foregroundStyle(.red)
                }.help("Show recording")
            } else {
                Button("Record", systemImage: "record.circle") { app.setupRecording() }
                    .labelStyle(.titleAndIcon).tint(.accentColor).buttonStyle(.glassProminent).help("Set up a recording (⇧⌘R)")
            }
        }
    }
}

private extension View {
    func messages(_ app: Workspace, sheet: Bool) -> some View {
        let notice = Binding<Notice?>(get: { (app.sheet != nil) == sheet ? app.notice : nil },
                                      set: { if $0 == nil { app.notice = nil } })
        let action = Binding<DestructiveAction?>(get: { (app.sheet != nil) == sheet ? app.confirmation : nil },
                                                set: { if $0 == nil { app.confirmation = nil } })
        return self.alert(item: notice) { item in
            Alert(title: Text("Voxwing"), message: Text(item.message), dismissButton: .default(Text("OK")))
        }
        .confirmationDialog(action.wrappedValue?.title ?? "", isPresented: Binding(
            get: { action.wrappedValue != nil }, set: { if !$0 { action.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: action.wrappedValue) { item in
                Button("Confirm", role: .destructive) { app.destroy(item) }
                Button("Cancel", role: .cancel) {}
            }
    }
}

struct LibrarySidebar: View {
    @Bindable var app: Workspace
    @FocusState private var searching: Bool

    var body: some View {
        let visible = app.visible
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search meetings", text: $app.query).textFieldStyle(.plain)
                    .focused($searching).onSubmit {
                        if let first = app.visible.first { app.show(first.id) }
                    }
                if !app.query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { app.query = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                } else {
                    Text("⌘F").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(.quaternary.opacity(0.7), in: .rect(cornerRadius: 10))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background { Button("Search") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
            List(selection: $app.destination) {
                Section {
                    Label("Home", systemImage: "house").tag(Destination.library)
                    // A badge outside the tag can hide the selection value from macOS List.
                    Label("Next steps", systemImage: "checklist")
                        .badge(app.openActionCount)
                        .tag(Destination.tasks)
                    Label("Upcoming", systemImage: "calendar").tag(Destination.calendar)
                    Label("Ask Voxwing", systemImage: "sparkles").tag(Destination.ask)
                }.font(.body.weight(.medium))
                Section {
                    if let tag = app.selectedTag {
                        Button(tag, systemImage: "xmark.circle.fill") { app.selectedTag = nil }
                            .buttonStyle(.plain).foregroundStyle(.tint)
                    }
                    ForEach(visible) { note in
                        MeetingRow(note: note, busy: app.busy[note.id] != nil)
                            .contextMenu { MeetingMenu(app: app, note: note) }
                            .tag(Destination.meeting(note.id))
                    }
                    if visible.isEmpty {
                        Text(app.query.isEmpty ? "No meetings here" : "No results")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } header: {
                    HStack {
                        Text(app.filter == .recent ? "Meetings" : app.filter.rawValue)
                        Spacer()
                        Menu("Filter", systemImage: app.filter == .recent && app.selectedTag == nil
                             ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") {
                            Picker("Collection", selection: $app.filter) {
                                ForEach(CollectionFilter.allCases) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.inline)
                            if !app.tags.isEmpty {
                                Divider()
                                Picker("Tag", selection: $app.selectedTag) {
                                    Text("All tags").tag(String?.none)
                                    ForEach(app.tags, id: \.self) { Text($0).tag(Optional($0)) }
                                }
                            }
                        }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Filter by collection or tag")
                    }
                }
            }.listStyle(.sidebar)
            HStack(spacing: 8) {
                BrandMark(size: 28)
                Text("Voxwing").font(.headline)
                Spacer()
                SmallAction(title: "Settings", symbol: "gearshape") { app.sheet = .settings(.general) }
            }.padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

struct MeetingRow: View {
    let note: Meeting
    var busy = false
    var body: some View {
        HStack(spacing: 9) {
            SourceBadge(note: note, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(note.title).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(note.startedAt.formatted(.dateTime.month(.abbreviated).day()))
                    if note.duration > 0 { Text("·"); Text(note.shortDuration) }
                    if note.localOnly { Image(systemName: "lock.fill").imageScale(.small) }
                }.foregroundStyle(.secondary).font(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
            if busy { ProgressView().controlSize(.mini) }
            else if note.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

struct MeetingMenu: View {
    let app: Workspace
    let note: Meeting
    var body: some View {
        Button("Meeting Details…", systemImage: "pencil") { app.sheet = .organize(note.id) }
        Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin") {
            app.change(note.id) { $0.pinned.toggle() }
        }
        Button(note.archived ? "Move to Recent" : "Archive", systemImage: "archivebox") {
            app.change(note.id) { $0.archived.toggle() }
        }.disabled(note.state == .recording)
        Divider()
        Group {
            Button("Summarize…", systemImage: "sparkles") { app.sheet = .recap(note.id) }
            if !note.tracks.isEmpty {
                Button("Transcribe…", systemImage: "waveform") { app.sheet = .transcribe(note.id) }
            }
            if note.previousRecap != nil {
                Button("Restore Previous Summary", systemImage: "arrow.uturn.backward") {
                    app.change(note.id) { $0.restoreRecap() }
                }
            }
            if note.previousTranscript != nil {
                Button("Restore Previous Transcript and Summary", systemImage: "clock.arrow.circlepath") {
                    app.restoreTranscript(note.id)
                }
            }
        }.disabled(note.state == .recording || app.busy[note.id] != nil)
        Menu("Copy and Export", systemImage: "square.and.arrow.up") { ExportMenu(app: app, note: note) }
        Divider()
        Group {
            if !note.tracks.isEmpty {
                Button("Delete Audio…", systemImage: "waveform.slash", role: .destructive) { app.confirmation = .audio(note.id) }
            }
            Button("Delete Meeting…", systemImage: "trash", role: .destructive) { app.confirmation = .note(note.id) }
        }.disabled(note.state == .recording || app.busy[note.id] != nil)
    }
}

struct ExportMenu: View {
    let app: Workspace
    let note: Meeting
    var body: some View {
        Button("Copy Summary", systemImage: "doc.on.doc") { app.copy(note.summaryText) }.disabled(note.recap.isEmpty)
        Button("Copy Transcript", systemImage: "quote.bubble") { app.copy(note.export(.text)) }.disabled(note.utterances.isEmpty)
        Button("Copy Follow-up Draft", systemImage: "envelope") { app.copy(note.followUp) }.disabled(note.recap.isEmpty)
        Divider()
        ForEach(ExportFormat.allCases) { format in
            Button(format.title + "…") { app.export(note, format: format) }
                .disabled([.text, .srt, .vtt].contains(format) && note.utterances.isEmpty)
        }
    }
}

extension Meeting {
    var followUp: String {
        var lines = ["Subject: " + title + " — follow-up", "", "Here’s what we covered on " + startedAt.formatted(date: .abbreviated, time: .omitted) + ".", ""]
        if let text = recap.overview.nonEmpty { lines += [render(text), ""] }
        for kind in [ItemKind.decision, .action, .question] {
            let items = recap.items.filter { $0.kind == kind && !$0.done }
            if items.isEmpty { continue }
            lines.append(kind.title)
            for item in items {
                let owner = item.owner.map { label($0) + " — " } ?? ""
                let due = item.due.nonEmpty.map { " (" + $0 + ")" } ?? ""
                lines.append("• " + owner + render(item.body) + due)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
