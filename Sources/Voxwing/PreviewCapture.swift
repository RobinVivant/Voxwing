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
                window.setContentSize(NSSize(width: 1120, height: 790))
                window.center()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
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
                try await capture(window, "ask", at: destination)
                app.destination = .library
                app.preferences.finishedSetup = false
                try await capture(window, "welcome", at: destination)
                app.preferences.writer = .codex
                app.sheet = .settings(.intelligence)
                try await settle()
                guard let settings = window.attachedSheet else { throw Failure.missingWindow }
                try await capture(settings, "settings", at: destination)
                app.sheet = nil
                try await settle()
                let menu = NSHostingController(rootView: MenuPanel(app: app).preferredColorScheme(.dark))
                let panel = NSPanel(contentRect: .init(origin: .zero, size: menu.view.fittingSize),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.appearance = NSAppearance(named: .darkAqua)
                panel.contentViewController = menu
                panel.center()
                panel.orderFront(nil)
                try await capture(panel, "menu", at: destination)
                panel.orderOut(nil)
                try Data("OK\n".utf8).write(to: destination.appending(path: "result"))
            } catch {
                print("Snapshot failure: \(error)")
            }
            NSApp.terminate(nil)
        }
    }

    private enum Failure: Error { case missingWindow, render }

    private static func settle() async throws {
        try await Task.sleep(for: .milliseconds(520))
    }

    private static func capture(_ window: NSWindow, _ name: String, at folder: URL) async throws {
        try await settle()
        window.displayIfNeeded()
        // Never request screen access. Only the exact demo window owned by this
        // process is eligible, even if wider permissions were granted manually.
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: { $0.windowID == window.windowNumber &&
            $0.owningApplication?.processID == getpid() }) else { throw Failure.missingWindow }
        let options = SCScreenshotConfiguration()
        options.showsCursor = false
        options.ignoreShadows = true
        options.dynamicRange = .sdr
        options.width = Int(window.frame.width * 2)
        options.height = Int(window.frame.height * 2)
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
