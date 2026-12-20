import LentoKit
import SwiftUI

/// Metronome controls: tempo fixes on the left, bar and click choices on the right.
struct MetronomePanel: View {
    let session: PracticeSession
    @State private var typedBPM = ""

    var body: some View {
        let m = session.metronome
        Panel(title: "Metronome") {
            HStack(spacing: 10) {
                Button(m.enabled ? "Metronome on" : "Metronome off") { session.toggleMetronome() }
                    .buttonStyle(.chip(active: m.enabled, accent: true))
                    .help("Switch the metronome on or off (K)")
                tempoReadout(m)
                Spacer()
                if session.isAnalyzing {
                    ProgressView().controlSize(.small)
                    Text("Finding the beat…").font(Theme.font(12)).foregroundStyle(Theme.secondary)
                } else {
                    extras(m)
                        .disabled(!m.enabled || session.beats == nil)
                        .opacity(m.enabled && session.beats != nil ? 1 : 0.4)
                }
            }
            Group {
                tempoRow(m)
                barRow(m)
                clickRow(m)
            }
            .disabled(!m.enabled || session.beats == nil)
            .opacity(m.enabled && session.beats != nil ? 1 : 0.4)
        }
    }

    // MARK: Rows

    private func tempoReadout(_ m: MetronomeSettings) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if m.enabled, let bpm = session.trackBPM {
                Text("\(Int(bpm.rounded()))").font(Theme.readout(22))
                Text("BPM").font(Theme.font(11, .semibold)).foregroundStyle(Theme.secondary)
                if session.settings.speed != 1 {
                    Text("· \(Int((bpm * session.settings.speed).rounded())) at this speed")
                        .font(Theme.font(12))
                        .foregroundStyle(Theme.accent)
                }
            }
        }
    }

    private func tempoRow(_ m: MetronomeSettings) -> some View {
        HStack(spacing: 6) {
            Theme.label("Tempo").frame(width: 58, alignment: .leading)
            Button("½") { session.halveTempo() }.buttonStyle(.chip).help("Half as many beats")
            Button("×2") { session.doubleTempo() }.buttonStyle(.chip).help("Twice as many beats")
            TextField("BPM", text: $typedBPM)
                .textFieldStyle(.plain)
                .font(Theme.readout(12))
                .frame(width: 44)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline))
                .onSubmit(submitTempo)
                .help("Type a tempo; Lento finds the beat near it and still follows the music")
            if m.tempoHint != nil {
                Button("Auto") { session.resetTempo() }.buttonStyle(.chip).help("Let Lento find the tempo")
            }
            Button("Tap") { session.tapBeat() }
                .buttonStyle(.chip)
                .help("Tap along while it plays (T). Four steady taps move the clicks to match.")
            Spacer(minLength: 12)
            Theme.label("Nudge")
            Button("−") { session.nudgeClicks(byMs: -10) }.buttonStyle(.chip).help("Clicks 10 ms earlier")
            Button(nudgeText(m.nudgeMs)) { session.resetNudge() }
                .buttonStyle(.plain)
                .font(Theme.readout(12))
                .foregroundStyle(m.nudgeMs == 0 ? Theme.secondary : Theme.accent)
                .frame(width: 52)
                .help("Click to reset")
            Button("+") { session.nudgeClicks(byMs: 10) }.buttonStyle(.chip).help("Clicks 10 ms later")
        }
    }

    private func barRow(_ m: MetronomeSettings) -> some View {
        HStack(spacing: 6) {
            Theme.label("Bar").frame(width: 58, alignment: .leading)
            ForEach([2, 3, 4, 6], id: \.self) { n in
                Button("\(n)") { session.setBeatsPerBar(n) }.buttonStyle(.chip(active: m.beatsPerBar == n))
            }
            Stepper("\(m.beatsPerBar) beats", value: Binding(
                get: { m.beatsPerBar },
                set: { session.setBeatsPerBar($0) }
            ), in: MetronomeSettings.beatsPerBarRange)
            .font(Theme.font(12))
            .fixedSize()
            Spacer(minLength: 12)
            Theme.label("Beat 1")
            Button { session.moveDownbeat(by: -1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.chip).help("Beat 1 one beat earlier")
            Button { session.moveDownbeat(by: 1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.chip).help("Beat 1 one beat later")
            Button("Here") { session.makeBeatOneHere() }
                .buttonStyle(.chip).help("Make the beat at the playhead beat 1")
        }
    }

    private func clickRow(_ m: MetronomeSettings) -> some View {
        HStack(spacing: 6) {
            Theme.label("Clicks").frame(width: 58, alignment: .leading)
            Button("Sound") { session.setClickSound(!m.sound) }.buttonStyle(.chip(active: m.sound))
            LentoSlider(value: m.volume, range: 0...1, origin: 0) { session.setClickVolume($0) }
                .frame(width: 110)
                .opacity(m.sound ? 1 : 0.4)
            ForEach([(1, "Beats"), (2, "8ths"), (3, "Triplets"), (4, "16ths")], id: \.0) { n, name in
                Button(name) { session.setSubdivision(n) }.buttonStyle(.chip(active: m.subdivision == n))
            }
        }
    }

    private func extras(_ m: MetronomeSettings) -> some View {
        HStack(spacing: 6) {
            Button("Count-in") { session.setCountIn(!m.countIn) }
                .buttonStyle(.chip(active: m.countIn))
                .help("One bar of clicks before playing and before each loop repeat")
            Button("Click only") { session.setClickOnly(!m.clickOnly) }
                .buttonStyle(.chip(active: m.clickOnly, accent: true))
                .help("Mute the recording and keep the clicks")
            Button("Light") { session.setBeatFlash(!m.flash) }
                .buttonStyle(.chip(active: m.flash))
                .help("Flash on every beat, amber on beat 1")
        }
    }

    // MARK: Helpers

    private func submitTempo() {
        let text = typedBPM.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let bpm = Double(text) else {
            session.message = "Type the tempo as a number, e.g. 96."
            return
        }
        session.setTempo(bpm)
        typedBPM = ""
    }

    private func nudgeText(_ ms: Int) -> String { ms == 0 ? "0 ms" : String(format: "%+d ms", ms) }
}

/// The flashing beat light and where the playhead is in the bar, shown beside the clock.
struct BeatReadout: View {
    let session: PracticeSession

    var body: some View {
        let m = session.metronome
        HStack(spacing: 10) {
            if m.flash { BeatLight(pulse: session.pulse) }
            if session.countingIn {
                Text("COUNT-IN")
                    .font(.custom("Avenir Next Demi Bold", size: 11))
                    .tracking(1.6)
                    .foregroundStyle(Theme.accent)
            } else if let pos = session.barPosition {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Theme.label(pos.bar == 0 ? "Pickup" : "Bar")
                    if pos.bar > 0 { Text("\(pos.bar)").font(Theme.readout(16)) }
                    Theme.label("Beat")
                    Text("\(pos.beat)").font(Theme.readout(16))
                }
            }
        }
    }
}

/// Lights up on every beat and fades; amber on beat 1.
struct BeatLight: View {
    let pulse: BeatPulse
    @State private var level = 0.0

    var body: some View {
        Circle()
            .fill(pulse.accent ? Theme.accent : Theme.text)
            .opacity(level)
            .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 1.5))
            .frame(width: 22, height: 22)
            .onChange(of: pulse) { _, _ in flash() }
            .accessibilityHidden(true)
    }

    private func flash() {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { level = 1 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            withAnimation(.easeOut(duration: 0.22)) { level = 0 }
        }
    }
}

/// Faint bar lines over the waveform, thinned out when bars are too close to see.
struct BarLines: View, Equatable {
    let frames: [Double]
    let total: Double

    var body: some View {
        Canvas { context, size in
            guard total > 0, frames.count > 1 else { return }
            let spacing = size.width * (frames[frames.count - 1] - frames[0]) / total / Double(frames.count - 1)
            let every = max(1, Int((6 / max(spacing, 0.01)).rounded(.up)))
            var path = Path()
            for (i, f) in frames.enumerated() where i % every == 0 {
                let x = size.width * f / total
                path.addRect(CGRect(x: x, y: 0, width: 0.75, height: size.height))
            }
            context.fill(path, with: .color(Theme.secondary.opacity(0.45)))
        }
        .allowsHitTesting(false)
    }
}
