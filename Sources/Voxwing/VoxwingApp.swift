import AppKit
import FinchEngine
import SwiftUI

@main
struct VoxwingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = Workspace()

    var body: some Scene {
        Window(Product.name, id: "library") {
            LibraryWindow(app: app)
                .onAppear { delegate.owner = app }
                .onOpenURL { url in
                    guard url.isFileURL, !app.demo else { return }
                    app.bootstrap()
                    app.importURLs([url])
                }
                .preferredColorScheme(app.preferences.theme.scheme)
        }
        .defaultSize(width: 1120, height: 790)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Recording…") { app.setupRecording() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("New Note") { app.activate(); app.newNote() }.keyboardShortcut("n")
                Button("Import…") { app.importPanel() }.keyboardShortcut("o")
                Button("Paste Transcript…") { app.present(.paste) }.keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { app.present(.settings(.general)) }.keyboardShortcut(",")
            }
            CommandMenu("Recording") {
                Button(app.session?.phase == .paused ? "Resume" : "Pause") { app.pauseRecording() }
                    .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(app.session?.canControl != true)
                Button("Bookmark Last 30 Seconds") { app.bookmarkRecent() }
                    .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(app.session?.canControl != true)
                Button("Mute or Unmute Microphone") { app.muteRecording() }.disabled(app.session?.microphone != true)
                Divider()
                Button("Stop Recording") { app.stopRecording() }.disabled(app.session == nil)
            }
            CommandGroup(replacing: .help) {
                Link("Voxwing Help", destination: Product.repository)
                Button("Show Example Meeting") { app.activate(); app.addExample() }
            }
        }

        MenuBarExtra {
            MenuPanel(app: app).preferredColorScheme(app.preferences.theme.scheme)
        } label: {
            if let live = app.session {
                Label(ClockText.time(live.elapsed), systemImage: live.phase == .paused ? "pause.circle" : "record.circle.fill")
            } else {
                Label("Voxwing", systemImage: "bird.fill")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

extension DisplayTheme {
    var scheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var owner: Workspace?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(locked), name: event, object: nil)
        }
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(unlocked), name: event, object: nil)
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(locked), name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(unlocked), name: .init("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func locked(_ event: Notification) {
        owner?.sessionGate.receive(event.name)
        owner?.prepareForSleep()
    }
    @objc private func unlocked(_ event: Notification) { owner?.sessionGate.receive(event.name) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let owner, let session = owner.session else { return .terminateNow }
        owner.stopRecording(analyze: false)
        Task {
            await session.ending?.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { owner?.shutdown() }
}
