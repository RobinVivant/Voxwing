import FinchEngine
import SwiftUI

struct CaptureControls: View {
    let app: Workspace
    let live: LiveSession

    var body: some View {
        VStack(spacing: 8) {
            controls
            if let plan = live.plan, live.delivering {
                HStack {
                    let writer = plan.options.writer
                    let status = plan.mode == .live ? "Live captions" : plan.mode == .after ? "Audio after recording" : "Transcript after recording"
                    Label(status + " · " + writer.title, systemImage: writer.isLocal ? "desktopcomputer" : "cloud.fill")
                    Spacer()
                    Button("Stop provider requests") { app.stopDelivery(live) }
                        .buttonStyle(.link).help("Keep recording locally. Anything already sent can’t be recalled.")
                }.font(.callout)
            }
        }.padding(12).background(.red.opacity(0.055), in: .rect(cornerRadius: 15))
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Circle().fill(live.phase == .paused ? .orange : .red).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(live.status).font(.caption).foregroundStyle(.secondary)
                Text(ClockText.time(live.elapsed)).font(.body.monospacedDigit().weight(.medium))
            }
            VStack(spacing: 3) {
                if live.microphone { meter("Mic", level: live.micLevel, color: .blue) }
                if !live.room { meter("Call", level: live.callLevel, color: .teal) }
            }
            Spacer()
            Group {
                if live.microphone {
                    SmallAction(title: live.micMuted ? "Unmute microphone" : "Mute this recording’s microphone",
                                symbol: live.micMuted ? "mic.slash.fill" : "mic.fill",
                                tint: live.micMuted ? .orange : .primary, perform: app.muteRecording)
                }
                SmallAction(title: "Bookmark last 30 seconds", symbol: "bookmark", tint: .primary, perform: app.bookmarkRecent)
                SmallAction(title: live.phase == .paused ? "Resume" : "Pause",
                            symbol: live.phase == .paused ? "play.fill" : "pause.fill", tint: .primary, perform: app.pauseRecording)
            }.disabled(!live.canControl)
            Button("Stop", systemImage: "stop.fill") { app.stopRecording() }
                .buttonStyle(.glassProminent).tint(.red).disabled(live.phase == .stopping)
        }
    }

    private func meter(_ name: String, level: Float, color: Color) -> some View {
        HStack {
            Text(name).font(.caption2).foregroundStyle(.secondary).frame(width: 22)
            ProgressView(value: Double(min(max(level * 4, 0), 1))).progressViewStyle(.linear)
                .tint(color).frame(maxWidth: 105).accessibilityLabel(name + " input")
        }
    }
}

struct PlaybackBar: View {
    let app: Workspace
    let note: Meeting
    @Bindable var player: Playback
    @State private var scrubbing: Double?
    @State private var resume = false

    var body: some View {
        HStack(spacing: 9) {
            Button(player.playing ? "Pause" : "Play", systemImage: player.playing ? "pause.fill" : "play.fill") {
                if player.playing { player.pause() } else { app.play(note) }
            }.labelStyle(.iconOnly).buttonStyle(.glassProminent).buttonBorderShape(.circle).help("Play or pause")
            SmallAction(title: "Back 10 seconds", symbol: "gobackward.10", tint: .primary) { seek(player.time - 10) }
            Text(ClockText.time(scrubbing ?? player.time)).font(.callout.monospacedDigit())
            Slider(value: Binding(get: { min(max(0, scrubbing ?? player.time), duration) }, set: { scrubbing = $0 }),
                   in: 0...duration) { editing in
                if editing {
                    resume = player.playing
                    player.pause()
                } else if let value = scrubbing {
                    seek(value)
                    scrubbing = nil
                    if resume { app.play(note, from: value) }
                }
            }.accessibilityLabel("Playhead")
            Text(ClockText.time(duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            SmallAction(title: "Forward 10 seconds", symbol: "goforward.10", tint: .primary) { seek(player.time + 10) }
            Menu {
                Picker("Speed", selection: $player.rate) {
                    ForEach([Float(0.65), 0.8, 1, 1.25, 1.5, 1.75, 2], id: \.self) { value in
                        Text(value.formatted() + "×").tag(value)
                    }
                }
                if note.tracks.count > 1 {
                    Divider()
                    ForEach(note.tracks, id: \.self) { track in
                        Toggle(track == .microphone ? "Microphone" : "Call audio", isOn: Binding(get: {
                            !player.muted.contains(track)
                        }, set: { enabled in
                            if enabled { player.muted.remove(track) } else { player.muted.insert(track) }
                        }))
                    }
                }
            } label: { Text(player.rate.formatted() + "×").monospacedDigit() }
            .fixedSize().help("Speed and tracks")
            SmallAction(title: "Bookmark playhead", symbol: "bookmark") { app.addBookmark(note.id, at: player.time) }
        }.padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
    }

    private var duration: Double { max(player.meetingID == note.id ? player.duration : note.duration, 0.01) }

    private func seek(_ time: Double) {
        guard let vault = app.vault else { return }
        do {
            try player.load(note, from: vault)
            player.seek(time)
        } catch { app.report(error) }
    }
}
