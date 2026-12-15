#if DEBUG
import AppKit
import FinchEngine
import ScreenCaptureKit
import SwiftUI

/// Developer snapshots use only the demo notebook. Run scripts/screenshots.sh
/// from the checkout. The release executable contains no snapshot entry point.
@MainActor
enum PreviewCapture {
    private static var started = false

    static func run(_ app: Workspace) {
        guard app.demo, !started, CommandLine.arguments.contains("--render-examples"),
              let folder = ProcessInfo.processInfo.environment["VOXWING_PREVIEW_OUTPUT"] else { return }
        started = true
        let destination = URL(filePath: folder, directoryHint: .isDirectory)
        Task {
            do {
                try await settle()
                let windows = NSApp.windows.filter { $0.contentView != nil && $0.frame.width > 620 && !$0.isSheet }
                guard let window = windows.first, let note = app.meetings.first else { throw Failure.missingWindow }
                print("Demo window visible=\(window.isVisible) frame=\(window.frame.size), screen=\(window.screen != nil)")
                window.setContentSize(NSSize(width: 1120, height: 828))
                position(window)
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                app.show(note.id)
                app.preferences.theme = .dark
                try await capture(window, "summary-dark", at: destination)
                app.preferences.theme = .light
                try await capture(window, "summary-light", at: destination)
                app.tab = .transcript
                try await capture(window, "transcript", at: destination)
                app.tab = .summary
                app.sheet = .speaker(note.id, "p1")
                try await settle()
                guard let speaker = window.attachedSheet else { throw Failure.missingWindow }
                try await capture(speaker, "speaker", at: destination)
                app.sheet = nil
                try await settle()
                app.destination = .tasks
                try await capture(window, "tasks", at: destination)
                app.destination = .ask
                app.ask("Who will test the build?", id: app.libraryChat, about: Array(app.meetings.prefix(3)),
                        with: .extracts, notes: false)
                await app.jobs[app.libraryChat]?.value
                try await capture(window, "ask", at: destination)
                app.destination = .library
                app.preferences.finishedSetup = false
                try await capture(window, "welcome", at: destination)
                app.preferences.finishedSetup = true
                app.preferences.detectMeetings = true
                app.sheet = .capture
                try await settle()
                guard window.attachedSheet != nil else { throw Failure.missingWindow }
                try await capture(window, "record", at: destination)
                app.sheet = nil
                try await settle()
                app.preferences.writer = .codex
                app.sheet = .settings(.intelligence)
                try await settle()
                guard let settings = window.attachedSheet else { throw Failure.missingWindow }
                try await capture(settings, "settings", at: destination)
                app.sheet = nil
                try await settle()
                let menu = NSHostingController(rootView: MenuPanel(app: app).preferredColorScheme(.dark))
                let panel = DemoPanel(contentRect: .init(origin: .zero, size: menu.view.fittingSize),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                panel.appearance = NSAppearance(named: .darkAqua)
                panel.contentViewController = menu
                position(panel)
                panel.makeKeyAndOrderFront(nil)
                try await capture(panel, "menu", at: destination)
                panel.orderOut(nil)
                window.makeKeyAndOrderFront(nil)
                app.show(note.id)
                app.change(note.id) { $0.rename("p1", to: "Maya Chen") }
                app.preferences.theme = .dark
                try await capture(window, "named", at: destination)
                try await captureLiveExample(app, note: note, window: window, at: destination)
                try Data("OK\n".utf8).write(to: destination.appending(path: "result"))
            } catch {
                print("Snapshot failure: \(error)")
            }
            NSApp.terminate(nil)
        }
    }

    /// Drive the recording controls with synthetic events. There is no device,
    /// tap, audio file or provider connection in the example library.
    private static func captureLiveExample(_ app: Workspace, note: Meeting, window: NSWindow, at destination: URL) async throws {
        let session = LiveSession(id: note.id, app: nil, microphone: true, room: false)
        app.change(note.id) { current in
            current.state = .recording
            current.origin = .call
            current.speakers = []
            current.utterances = []
            current.recap = Recap()
            current.duration = 0
        }
        app.session = session
        defer { app.session = nil }
        session.phase = .recording
        for line in note.utterances.prefix(10) {
            let source: AudioSource = line.track == .microphone ? .microphone : .system
            app.receive(.transcript(.init(source: source, start: line.start, end: line.end,
                                          text: line.text, isFinal: true)), in: session)
        }
        app.receive(.levels(elapsed: 1114, microphone: 0.19, system: 0.032), in: session)
        app.receive(.transcript(.init(source: .microphone, start: 1111, end: 1114,
                                     text: "I’ll test the build as soon as", isFinal: false)), in: session)
        app.tab = .transcript
        try await capture(window, "live", at: destination)
    }

    private enum Failure: Error { case missingWindow, render }
    private final class DemoPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private static func settle() async throws {
        try await Task.sleep(for: .milliseconds(520))
    }

    private static func position(_ window: NSWindow) {
        let screens = NSScreen.screens.filter { $0.visibleFrame.width >= window.frame.width &&
            $0.visibleFrame.height >= window.frame.height }
        guard let screen = screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor })
        else { window.center(); return }
        let bounds = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: (bounds.midX - window.frame.width / 2).rounded(),
                                      y: (bounds.midY - window.frame.height / 2).rounded()))
    }

    private static func capture(_ window: NSWindow, _ name: String, at folder: URL) async throws {
        try await settle()
        window.displayIfNeeded()
        // Never request screen access. Only the exact demo window owned by this
        // process is eligible, even if wider permissions were granted manually.
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: { $0.windowID == window.windowNumber &&
            $0.owningApplication?.processID == getpid() }) else { throw Failure.missingWindow }
        let frame = window.sheetParent?.frame ?? window.frame
        let options = SCScreenshotConfiguration()
        options.showsCursor = false
        options.ignoreShadows = true
        options.dynamicRange = .sdr
        options.width = Int(frame.width * window.backingScaleFactor)
        options.height = Int(frame.height * window.backingScaleFactor)
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let capture = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: options)
        guard let image = capture.sdrImage else { throw Failure.render }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { throw Failure.render }
        try data.write(to: folder.appending(path: name + ".png"), options: .withoutOverwriting)
        print("\(name) \(rep.pixelsWide)×\(rep.pixelsHigh)")
    }
}
#endif
