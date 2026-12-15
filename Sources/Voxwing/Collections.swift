import AppKit
import FinchEngine
import SwiftUI

struct AgendaView: View {
    let app: Workspace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Upcoming").font(.largeTitle.bold())
                    Spacer()
                    if app.preferences.calendar {
                        Button("Refresh", systemImage: "arrow.clockwise", action: app.refreshEvents).buttonStyle(.glass)
                    }
                }
                if !app.preferences.calendar || !app.calendar.authorized {
                    ContentUnavailableView {
                        Label("Connect Calendar", systemImage: "calendar.badge.plus")
                    } description: {
                        Text("See meetings in the next 24 hours, join calls and use attendee names as suggestions. macOS asks for full access. Voxwing only reads events.")
                            .frame(maxWidth: 360)
                    } actions: {
                        Button("Connect Calendar…", action: app.enableCalendar).buttonStyle(.glassProminent).disabled(app.demo)
                    }.padding(.top, 76)
                } else if app.events.isEmpty {
                    ContentUnavailableView("Nothing scheduled", systemImage: "calendar", description: Text("No meetings in the next 24 hours."))
                        .padding(.top, 76)
                } else {
                    Text("Next 24 hours").foregroundStyle(.secondary)
                    ForEach(app.events) { EventRow(app: app, event: $0) }
                }
            }.frame(maxWidth: 820, alignment: .leading).padding(32).frame(maxWidth: .infinity)
        }.onAppear { app.refreshEvents() }
    }
}

struct EventRow: View {
    let app: Workspace
    let event: CalendarMeeting
    private var related: Meeting? {
        app.meetings.first { $0.calendarTitle == event.title || $0.title.caseInsensitiveCompare(event.title) == .orderedSame }
    }

    var body: some View {
        SectionSurface {
            HStack(alignment: .center, spacing: 14) {
                VStack(spacing: 0) {
                    Text(event.start.formatted(.dateTime.month(.abbreviated))).font(.caption.bold()).foregroundStyle(.red)
                    Text(event.start.formatted(.dateTime.day())).font(.title.weight(.medium)).monospacedDigit()
                }.frame(width: 46, height: 46).background(.background, in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.title).font(.headline).lineLimit(2)
                    Text(event.start.formatted(date: .omitted, time: .shortened) + " – " + event.end.formatted(date: .omitted, time: .shortened)
                         + (event.calendarName.isEmpty ? "" : " · " + event.calendarName))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let url = event.joinURL {
                    Button("Join", systemImage: "video") { NSWorkspace.shared.open(url) }.buttonStyle(.glass)
                }
                Button("Record…") { app.setupRecording(event: event) }.buttonStyle(.glassProminent)
                    .disabled(app.session != nil)
            }
            if !event.names.isEmpty {
                Label(event.names.joined(separator: ", "), systemImage: "person.2")
                    .foregroundStyle(.secondary).font(.callout).lineLimit(2)
            }
            if let prior = related {
                Divider()
                Button { app.show(prior.id) } label: {
                    Label("Last meeting on \(prior.startedAt.formatted(date: .abbreviated, time: .omitted)) · \(prior.openActions.count) open tasks",
                          systemImage: "clock.arrow.circlepath")
                }.buttonStyle(.link)
                if let line = prior.recap.overview.nonEmpty { Text(prior.render(line)).lineLimit(3) }
            }
        }
    }
}

struct FollowUpGroup: Identifiable {
    let note: Meeting
    let items: [RecapItem]
    var id: UUID { note.id }

    static func matching(_ meetings: [Meeting], completed: Bool = false, mine: Bool = false,
                         filter: String = "") -> [Self] {
        let query = filter.trimmed
        return meetings.compactMap { note in
            guard !note.archived else { return nil }
            let matchesTitle = query.isEmpty || note.title.localizedStandardContains(query)
            let items = note.recap.items.filter { item in
                guard item.kind == .action, item.done == completed else { return false }
                if mine && item.owner.flatMap(note.speaker)?.isMe != true { return false }
                return matchesTitle || item.due.localizedStandardContains(query)
                    || item.owner.map { note.label($0).localizedStandardContains(query) } == true
                    || note.render(item.body).localizedStandardContains(query)
            }
            return items.isEmpty ? nil : Self(note: note, items: items)
        }
    }
}

struct FollowUps: View {
    let app: Workspace
    @State private var completed = false
    @State private var mine = false
    @State private var filter = ""

    var body: some View {
        let groups = FollowUpGroup.matching(app.meetings, completed: completed, mine: mine, filter: filter)
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Next steps").font(.largeTitle.bold())
                Spacer()
                Picker("Status", selection: $completed) {
                    Text("Open").tag(false)
                    Text("Done").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 160)
            }
            HStack(spacing: 16) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter by person, meeting or task", text: $filter).textFieldStyle(.plain)
                Toggle("Assigned to me", isOn: $mine).toggleStyle(.checkbox)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(groups) { group in
                        let note = group.note
                        Section {
                            ForEach(group.items) { RecapRow(app: app, note: note, item: $0) }
                        } header: {
                            Button { app.show(note.id) } label: {
                                HStack {
                                    SourceBadge(note: note, size: 25)
                                    Text(note.title).font(.headline)
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary).imageScale(.small)
                                    Spacer()
                                    Text(note.startedAt, style: .date).font(.callout).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).padding(.top, group.id == groups.first?.id ? 0 : 15)
                        }
                    }
                    if groups.isEmpty {
                        ContentUnavailableView(completed ? "No completed tasks" : "No open tasks",
                                               systemImage: "checkmark.circle",
                                               description: Text("Tasks from unarchived meeting summaries appear here."))
                            .padding(.top, 60)
                    }
                }.padding(.bottom, 40)
            }
        }
        .padding(.horizontal, 32).padding(.top, 26).frame(maxWidth: 880)
    }
}
