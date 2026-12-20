import LentoKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let session: PracticeSession
    let actions: AppActions
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 14) {
            header
            if session.isLoaded {
                WaveformView(session: session)
                transport
                HStack(alignment: .top, spacing: 14) {
                    SpeedPanel(session: session)
                    PitchPanel(session: session)
                    LoopPanel(session: session)
                }
                .frame(height: 200)
                HStack(alignment: .top, spacing: 14) {
                    MetronomePanel(session: session)
                        .frame(minWidth: 600)
                    MarkersPanel(session: session)
                }
                .frame(minHeight: 196)
            } else {
                emptyState
            }
            footer
        }
        .padding(18)
        .frame(minWidth: 1000, minHeight: 760)
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .overlay { if let p = session.exportProgress { exportOverlay(p) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            Task { await session.open(url) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .task(id: session.message) {
            guard session.message != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            session.message = nil
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("LENTO")
                .font(.custom("Avenir Next Demi Bold", size: 13))
                .tracking(4)
                .foregroundStyle(Theme.accent)
            Text(session.isLoaded ? session.title : "")
                .font(Theme.font(17, .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if session.isLoading { ProgressView().controlSize(.small) }
            Button("Open…") { actions.open() }.buttonStyle(.chip)
            Menu("Export") {
                Button("Whole track…") { actions.export(loopOnly: false) }
                Button("Loop only…") { actions.export(loopOnly: true) }.disabled(!session.settings.hasLoop)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(Theme.font(12, .semibold))
            .disabled(!session.isLoaded)
        }
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button { session.returnToStart() } label: { Image(systemName: "backward.end.fill") }
                .buttonStyle(.chip)
                .help(session.settings.loopEnabled ? "Back to A (Return)" : "Back to start (Return)")
            Button { session.togglePlay() } label: {
                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.background)
                    .frame(width: 48, height: 48)
                    .background(Theme.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Play / pause (Space)")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(TimeFormat.clock(frames: session.position, sampleRate: session.sampleRate))
                    .font(Theme.readout(22))
                Text("/ " + TimeFormat.clock(frames: session.frameCount, sampleRate: session.sampleRate))
                    .font(Theme.readout(14))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
            if session.metronome.enabled, session.beats != nil {
                BeatReadout(session: session)
            } else {
                Text("Drag across the waveform to loop a passage. Click to jump.")
                    .font(Theme.font(12))
                    .foregroundStyle(Theme.faint)
            }
        }
        .frame(height: 48)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(dropTargeted ? Theme.accent : Theme.faint)
            Text("Drop an audio file here")
                .font(Theme.font(22, .semibold))
            Text("or press ⌘O.  MP3, M4A, WAV, AIFF, FLAC, CAF.")
                .font(Theme.font(13))
                .foregroundStyle(Theme.secondary)
            Button("Open a file…") { actions.open() }.buttonStyle(.chip(active: true, accent: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(dropTargeted ? Theme.accent : Theme.hairline, style: StrokeStyle(lineWidth: 1.5, dash: [6, 6]))
        )
    }

    private var footer: some View {
        HStack {
            if let message = session.message {
                Text(message).font(Theme.font(12)).foregroundStyle(Theme.text)
            }
            Spacer()
            Text("Space play · Return back · [ ] A/B · L loop · M marker · K metronome · T tap · ↑↓ speed · ←→ 5 s (⇧ 1)")
                .font(Theme.font(11))
                .foregroundStyle(Theme.faint)
        }
        .frame(height: 16)
    }

    private func exportOverlay(_ progress: Double) -> some View {
        ZStack {
            Theme.background.opacity(0.75)
            VStack(alignment: .leading, spacing: 12) {
                Theme.label("Exporting")
                ProgressView(value: progress).tint(Theme.accent).frame(width: 280)
                HStack {
                    Text("\(Int(progress * 100))%").font(Theme.readout(13)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Button("Cancel") { session.cancelExport() }.buttonStyle(.chip)
                }
            }
            .padding(20)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
        }
    }
}
