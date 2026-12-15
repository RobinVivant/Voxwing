import AppKit
import FinchEngine
import ServiceManagement
import SwiftUI

struct SettingsPanel: View {
    @Bindable var app: Workspace
    @State private var page: SettingsPage
    @Environment(\.dismiss) private var dismiss

    init(app: Workspace, page: SettingsPage) {
        self.app = app
        _page = State(initialValue: page)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    BrandMark(size: 36)
                    Text("Voxwing").font(.title3.bold())
                }.padding(.horizontal, 12).padding(.top, 16)
                List(SettingsPage.allCases, selection: $page) { item in
                    Label(item.rawValue, systemImage: item.symbol).tag(item)
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
            }.frame(width: 188)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(page.rawValue).font(.title2.bold())
                    Spacer()
                    if let message = app.banner { Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.glass)
                }.padding(.horizontal, 22).padding(.top, 18)
                Form {
                    switch page {
                    case .general: GeneralSettings(app: app)
                    case .recording: RecordingSettings(app: app)
                    case .models: SpeechSettingsPage(app: app)
                    case .intelligence: ProviderSettings(app: app)
                    case .privacy: PrivacySettings(app: app)
                    case .voices: VoiceSettings(app: app)
                    case .agents: AgentSettings(app: app)
                    case .about: AboutView(app: app)
                    }
                }
                .id(page)
                .formStyle(.grouped).scrollContentBackground(.hidden)
            }.background(.background.secondary)
        }
        .frame(width: 774, height: 565)
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @Bindable var app: Workspace
    @State private var launch = SMAppService.mainApp.status == .enabled
    @State private var approval = SMAppService.mainApp.status == .requiresApproval
    var body: some View {
        Section {
            Picker("Appearance", selection: $app.preferences.theme) {
                ForEach(DisplayTheme.allCases) { Text($0.rawValue).tag($0) }
            }
            // Swift 6.3 crashes generating the isolated setter for a direct method reference.
            Toggle("Open at login", isOn: Binding(get: { launch }, set: { changeLaunch($0) })).disabled(app.demo)
            if approval {
                Button("Review Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Toggle("Floating controls during recording", isOn: $app.preferences.floatingControls)
        }
        Section("Keyboard") {
            Toggle("Global shortcuts", isOn: $app.preferences.shortcuts)
            if let error = app.shortcutStatus { Text(error).foregroundStyle(.orange) }
            ForEach(ShortcutController.keys.indices, id: \.self) { i in
                let shortcut = ShortcutController.keys[i]
                LabeledContent(shortcut.2) {
                    Text("⌃⌥" + shortcut.1).font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 3).background(.quaternary, in: .rect(cornerRadius: 6))
                }
            }
        }
        Section {
            Button("Explore an example meeting") {
                app.sheet = nil
                app.addExample()
            }
        }
    }

    private func changeLaunch(_ value: Bool) {
        guard !app.demo else { return }
        Task {
            do {
                if value { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch { app.report(error) }
            launch = SMAppService.mainApp.status == .enabled
            approval = SMAppService.mainApp.status == .requiresApproval
        }
    }
}

private struct RecordingSettings: View {
    @Bindable var app: Workspace
    @State private var confirmAuto = false
    @State private var trusted = ParticipantHints.authorized

    var body: some View {
        Section("Call detection") {
            Toggle("Detect when a call starts", isOn: $app.preferences.detectMeetings)
            Hint("Voxwing looks for an app using input and output together for three seconds. Music playback alone won’t trigger a prompt.")
            if !app.preferences.finishedSetup {
                Button("Finish setup and apply detection settings") { app.preferences.finishedSetup = true }
            }
            if app.preferences.detectMeetings {
                Toggle("Include unfamiliar apps", isOn: $app.preferences.includeUnknown)
                Toggle("Stop 15 seconds after the call ends", isOn: $app.preferences.stopAfterCall)
                Toggle("Record recognized calls after a countdown", isOn: Binding(get: { app.preferences.autoStart }, set: {
                    if $0 { confirmAuto = true } else { app.preferences.autoStart = false }
                }))
                if app.preferences.autoStart {
                    Stepper("Countdown · \(app.preferences.autoDelay) seconds", value: $app.preferences.autoDelay, in: 5...60, step: 5)
                    Hint("Requires an authorized microphone and captures the app’s entire audio output, including other browser tabs.")
                }
                TextField("Ignored bundle IDs", text: $app.preferences.ignoreApps, prompt: Text("com.example.app, …"))
                if !app.applications.isEmpty {
                    Menu("Ignore an active app") {
                        ForEach(app.applications) { audio in
                            Button(audio.name) {
                                app.preferences.ignoreApps = app.preferences.exclusions.union([audio.bundleID]).sorted().joined(separator: ", ")
                            }
                        }
                    }
                }
            }
            if let warning = app.detectionIssue { Hint(warning) }
        }
        .confirmationDialog("Automatically record detected calls?", isPresented: $confirmAuto, titleVisibility: .visible) {
            Button("Enable automatic recording") { app.preferences.autoStart = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use only with permission from everyone involved. The countdown gives you time to cancel. A browser or call app can be detected even when no meeting is in progress.")
        }
        Section("Meeting context") {
            Toggle("Show upcoming calendar events", isOn: Binding(get: { app.preferences.calendar }, set: { enabled in
                if enabled { app.enableCalendar() } else { app.preferences.calendar = false; app.preferences.calendarReminder = false }
            })).disabled(app.demo)
            if app.preferences.calendar {
                Toggle("Remind me a minute before meetings", isOn: $app.preferences.calendarReminder)
            }
            Toggle("Suggest the active speaker’s name", isOn: $app.preferences.participantHints).disabled(app.demo)
            if app.preferences.participantHints {
                Hint("Voxwing looks for speaker labels in the foreground call window of Zoom, Teams, FaceTime or Webex. It needs Accessibility access. Browser content is excluded.")
                if !trusted {
                    Button("Allow Accessibility…") { trusted = ParticipantHints.request() }
                }
            }
        }.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = ParticipantHints.authorized
        }
    }
}

private struct PrivacySettings: View {
    @Bindable var app: Workspace

    var body: some View {
        Section("Library") {
            Label("Encrypted notes and voice profiles", systemImage: "lock.shield")
            Hint("Voxwing uses AES-GCM and a key in your login keychain. Audio files are separate, restricted to your Mac account and unencrypted by Voxwing. Use FileVault to protect your disk.")
            Picker("Delete audio", selection: Binding(get: { app.preferences.lifetime }, set: { policy in
                if policy == .keep { app.preferences.lifetime = policy }
                else if app.preferences.lifetime != policy { app.confirmation = .retention(policy) }
            })) {
                ForEach(AudioLifetime.allCases) { Text($0.rawValue).tag($0) }
            }
            Hint("Retention covers existing recordings too. Export or copy anything you want to keep first. Deleting audio disables playback and re-transcription.")
            if let vault = app.vault {
                Button("Show local files in Finder") { NSWorkspace.shared.open(vault.root) }
            }
        }
        Section("Data sharing") {
            Hint("Remote processing requires a confirmation. Private meetings exclude cloud requests and local agents. Your local model server can still handle content, so only configure servers you trust.")
            Hint("The search index lives in memory. Calendar access and speaker suggestions are optional. Locking this Mac stops active recording and pauses playback.")
            Button("Open Privacy & Security…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}

private struct VoiceSettings: View {
    @Bindable var app: Workspace
    var body: some View {
        Section {
            Toggle("Suggest names from saved voices", isOn: $app.preferences.matchVoices)
            Hint("After speaker separation, click a speaker and choose to remember their voice. Store a profile only with permission. Similar voices and noisy calls can lead to incorrect suggestions.")
            if !app.preferences.speakerSeparation { Hint("Turn on speaker separation under Speech to match future recordings.") }
        }
        Section("Voice profiles") {
            if app.knownVoices.isEmpty { Hint("There are no saved voices on this Mac.") }
            ForEach(app.knownVoices) { voice in
                HStack {
                    Image(systemName: "person.wave.2").foregroundStyle(.tint)
                    VStack(alignment: .leading) {
                        Text(voice.name).fontWeight(.medium)
                        Text(voice.enrolled, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Forget…", role: .destructive) { app.confirmation = .voice(voice.id) }
                }
            }
        }
    }
}

private struct AgentSettings: View {
    @Bindable var app: Workspace
    private var helper: String { Bundle.main.bundleURL.appending(path: "Contents/MacOS/voxwing-mcp").path }
    var body: some View {
        Section {
            Toggle("Allow read-only local agent access", isOn: $app.preferences.agentAccess).disabled(app.demo)
            Hint("For this launch, any process running as your Mac user can read selected meetings’ titles, dates, speakers, summaries, notes and transcripts. Agents may send text to a cloud model. Audio and voice profiles are excluded.")
            if app.preferences.agentAccess {
                Label(app.agentStatus ? "Listening on a local socket" : "Server stopped",
                      systemImage: app.agentStatus ? "checkmark.circle" : "exclamationmark.triangle")
            }
        }
        Section("MCP server") {
            Text(helper).font(.system(.caption, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button("Copy executable path") { app.copy(helper) }
            Hint("Register as a stdio server with no arguments. Voxwing must be running. Nothing is registered automatically.")
        }
        Section("Shared meetings") {
            let available = app.meetings.filter { !$0.localOnly && $0.state == .ready }
            if available.isEmpty { Hint("No eligible meetings.") }
            ForEach(available) { note in
                Toggle(note.title, isOn: Binding(get: { note.shareWithAgents }, set: { value in
                    app.setPrivacy(note.id, local: false, share: value)
                })).disabled(!app.preferences.agentAccess && !note.shareWithAgents)
            }
        }
    }
}

private struct AboutView: View {
    let app: Workspace
    var body: some View {
        Section {
            VStack(spacing: 7) {
                BrandMark(size: 104)
                Text("Voxwing").font(.title.bold())
                Text("Version " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"))
                    .foregroundStyle(.secondary)
                Text("Meeting notes for Apple silicon").font(.body)
                if app.demo { Text("Example library").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
        }
        Section {
            Link("GitHub repository", destination: Product.repository)
            Link("Report an issue", destination: Product.repository.appending(path: "issues"))
            if let path = Bundle.main.resourceURL?.appending(path: "Licenses") {
                Button("Licenses and acknowledgments") { NSWorkspace.shared.open(path) }
            }
            Hint("© 2026 Robin Vivant. Released under the MIT License. Optional speech models have separate licenses.")
        }
    }
}
