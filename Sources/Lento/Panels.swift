import LentoKit
import SwiftUI

struct SpeedPanel: View {
    let session: PracticeSession
    private let presets = [50, 60, 75, 90, 100]

    var body: some View {
        let speed = session.settings.speed
        let percent = Int((speed * 100).rounded())
        Panel(title: "Speed") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(percent)")
                    .font(Theme.readout(44))
                    .foregroundStyle(percent == 100 ? Theme.text : Theme.accent)
                Text("%").font(Theme.font(18, .semibold)).foregroundStyle(Theme.secondary)
                Spacer()
                Button("−") { session.nudgeSpeed(byPercent: -1) }.buttonStyle(.chip)
                Button("+") { session.nudgeSpeed(byPercent: 1) }.buttonStyle(.chip)
            }
            LentoSlider(value: speed, range: TrackSettings.speedRange, origin: 1.0) { session.setSpeed($0) }
            HStack(spacing: 6) {
                ForEach(presets, id: \.self) { p in
                    Button("\(p)") { session.setSpeed(Double(p) / 100) }
                        .buttonStyle(.chip(active: percent == p))
                }
            }
        }
    }
}

struct PitchPanel: View {
    let session: PracticeSession

    var body: some View {
        let s = session.settings
        let shifted = s.semitones != 0 || s.cents != 0
        Panel(title: "Pitch") {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                readout(value: s.semitones, unit: "st", on: s.semitones != 0)
                readout(value: s.cents, unit: "¢", on: s.cents != 0)
                Spacer()
                Button("Reset") { session.resetPitch() }
                    .buttonStyle(.chip)
                    .disabled(!shifted)
                    .opacity(shifted ? 1 : 0.4)
            }
            HStack(spacing: 8) {
                Theme.label("Semitones").frame(width: 76, alignment: .leading)
                Button("−") { session.setSemitones(s.semitones - 1) }.buttonStyle(.chip)
                Button("+") { session.setSemitones(s.semitones + 1) }.buttonStyle(.chip)
                Spacer()
            }
            HStack(spacing: 8) {
                Theme.label("Cents").frame(width: 76, alignment: .leading)
                LentoSlider(value: Double(s.cents), range: -50...50, origin: 0, step: 1) {
                    session.setCents(Int($0))
                }
            }
            Text(TimeFormat.concertA(semitones: s.totalSemitones))
                .font(Theme.font(12))
                .foregroundStyle(shifted ? Theme.accent : Theme.secondary)
        }
    }

    private func readout(value: Int, unit: String, on: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value > 0 ? "+\(value)" : "\(value)")
                .font(Theme.readout(30))
                .foregroundStyle(on ? Theme.accent : Theme.text)
            Text(unit).font(Theme.font(14, .semibold)).foregroundStyle(Theme.secondary)
        }
    }
}

struct LoopPanel: View {
    let session: PracticeSession

    var body: some View {
        let s = session.settings
        Panel(title: "Loop") {
            HStack(spacing: 10) {
                point("A", s.loopStart) { session.setLoopA() }
                point("B", s.loopEnd) { session.setLoopB() }
            }
            HStack(spacing: 6) {
                Button(s.loopEnabled ? "Looping" : "Loop off") { session.toggleLoop() }
                    .buttonStyle(.chip(active: s.loopEnabled, accent: true))
                Button("Clear") { session.clearLoop() }
                    .buttonStyle(.chip)
                    .disabled(s.loopStart == nil && s.loopEnd == nil)
                Spacer()
            }
            stepUpRow(s.stepUp)
        }
    }

    private func point(_ name: String, _ frame: Int64?, set: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(name).font(Theme.font(13, .bold)).foregroundStyle(Theme.secondary)
            Text(frame.map { TimeFormat.clock(frames: $0, sampleRate: session.sampleRate) } ?? "—")
                .font(Theme.readout(15))
                .foregroundStyle(frame == nil ? Theme.faint : Theme.text)
                .frame(minWidth: 56, alignment: .leading)
            Button("Set") { set() }.buttonStyle(.chip)
        }
    }

    private func stepUpRow(_ step: StepUp) -> some View {
        HStack(spacing: 6) {
            Button("Speed up each pass") {
                session.setStepUp(change(step) { $0.enabled.toggle() })
            }
            .buttonStyle(.chip(active: step.enabled))
            if step.enabled {
                Stepper("+\(step.stepPercent)%", value: Binding(
                    get: { step.stepPercent },
                    set: { v in session.setStepUp(change(step) { $0.stepPercent = v }) }
                ), in: 1...25)
                Stepper("to \(step.targetPercent)%", value: Binding(
                    get: { step.targetPercent },
                    set: { v in session.setStepUp(change(step) { $0.targetPercent = v }) }
                ), in: 30...150, step: 5)
            }
        }
        .font(Theme.font(12))
        .foregroundStyle(Theme.text)
    }

    private func change(_ step: StepUp, _ edit: (inout StepUp) -> Void) -> StepUp {
        var copy = step
        edit(&copy)
        return copy
    }
}

struct MarkersPanel: View {
    let session: PracticeSession

    var body: some View {
        Panel(title: "Markers") {
            if session.settings.markers.isEmpty {
                Text("Press M while playing to drop a marker, e.g. at rehearsal letters.")
                    .font(Theme.font(12))
                    .foregroundStyle(Theme.faint)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(session.settings.markers) { MarkerRow(session: session, marker: $0) }
                    }
                }
            }
            Spacer(minLength: 0)
            Button("Add marker at playhead") { session.addMarker() }.buttonStyle(.chip)
        }
    }
}

private struct MarkerRow: View {
    let session: PracticeSession
    let marker: Marker
    @State private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            Button(TimeFormat.clock(frames: marker.frame, sampleRate: session.sampleRate)) {
                session.seek(to: marker.frame)
            }
            .buttonStyle(.plain)
            .font(Theme.readout(12))
            .foregroundStyle(Theme.secondary)
            .frame(width: 54, alignment: .leading)
            .help("Jump here")
            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .font(Theme.font(13))
                .foregroundStyle(Theme.text)
                .onSubmit { session.renameMarker(marker.id, to: name) }
                .onAppear { name = marker.name }
                .onChange(of: marker.name) { _, new in name = new }
            Button {
                session.setLoop(from: marker.frame, to: nextFrame())
            } label: { Text("Loop") }
                .buttonStyle(.chip)
                .help("Loop from here to the next marker")
            Button { session.deleteMarker(marker.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.faint)
                .help("Delete marker")
        }
        .padding(.vertical, 3)
    }

    private func nextFrame() -> Int64 {
        session.settings.markers.first { $0.frame > marker.frame }?.frame ?? session.frameCount
    }
}
