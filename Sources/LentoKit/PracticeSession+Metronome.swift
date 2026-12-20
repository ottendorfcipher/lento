import Foundation
import LentoCore

/// One flash of the beat light: `count` changes on every beat, `accent` marks beat 1.
public struct BeatPulse: Equatable, Sendable {
    public let count: Int64
    public let accent: Bool

    public init(count: Int64 = 0, accent: Bool = false) {
        self.count = count
        self.accent = accent
    }
}

/// A tap from the user: where the track was (source frame) and when (seconds, monotonic).
struct TapSample: Equatable {
    let frame: Double
    let time: TimeInterval
}

/// Taps further apart than this start a new set.
private let tapResetSeconds = 2.0
/// Taps that disagree with the found tempo by more than this (in octaves, about 9%) re-find it.
private let tapTempoTolerance = 0.12
private let tapsKept = 8
private let tapsNeeded = 4

extension PracticeSession {
    public var metronome: MetronomeSettings { settings.metronome }

    /// Tempo of the track around the playhead (before the speed change).
    public var trackBPM: Double? {
        beats.flatMap { BeatGrid.localBPM(at: Double(position), beats: $0.beats, sampleRate: sampleRate) }
    }

    public var barPosition: BarPosition? {
        beats.flatMap { BeatGrid.barPosition(at: Double(position), $0, settings.metronome) }
    }

    /// Where each bar starts (source frames), for drawing bar lines on the waveform.
    public var barLines: [Double] {
        guard let beats, settings.metronome.enabled else { return [] }
        let m = settings.metronome
        let phase = BeatGrid.phase(beats, m)
        return beats.beats.enumerated().compactMap { i, b in
            BeatGrid.positiveMod(i - phase, m.beatsPerBar) == 0 ? b + Double(m.nudgeMs) / 1000 * sampleRate : nil
        }
    }

    // MARK: Switches

    public func setMetronomeEnabled(_ on: Bool) {
        updateMetronome { $0.enabled = on }
        if on, beats == nil, !isAnalyzing { analyzeBeats() }
    }

    public func toggleMetronome() { setMetronomeEnabled(!settings.metronome.enabled) }
    public func setClickSound(_ on: Bool) { updateMetronome { $0.sound = on } }
    public func setClickVolume(_ volume: Double) { updateMetronome { $0.volume = volume } }
    public func setBeatFlash(_ on: Bool) { updateMetronome { $0.flash = on } }
    public func setClickOnly(_ on: Bool) { updateMetronome { $0.clickOnly = on } }
    public func setCountIn(_ on: Bool) { updateMetronome { $0.countIn = on } }
    public func setSubdivision(_ clicksPerBeat: Int) { updateMetronome { $0.subdivision = clicksPerBeat } }

    // MARK: Bars

    /// New meter: Lento guesses beat 1 again.
    public func setBeatsPerBar(_ beats: Int) {
        updateMetronome { $0.beatsPerBar = beats; $0.downbeatShift = 0 }
    }

    public func moveDownbeat(by beats: Int) { updateMetronome { $0.downbeatShift += beats } }

    /// Makes the beat nearest the playhead beat 1.
    public func makeBeatOneHere() {
        guard let beats, !beats.beats.isEmpty else { return }
        let here = Double(position)
        let nearest = beats.beats.indices.min { abs(beats.beats[$0] - here) < abs(beats.beats[$1] - here) } ?? 0
        let m = settings.metronome
        let guess = BeatGrid.downbeatPhase(strengths: beats.strengths, beatsPerBar: m.beatsPerBar)
        updateMetronome { $0.downbeatShift = BeatGrid.positiveMod(nearest - guess, m.beatsPerBar) }
    }

    // MARK: Tempo

    public func halveTempo() { retune(by: 0.5) }
    public func doubleTempo() { retune(by: 2) }

    /// Finds the beat again close to a typed tempo, still following the music.
    public func setTempo(_ bpm: Double) {
        guard bpm.isFinite, MetronomeSettings.bpmRange.contains(bpm) else {
            let r = MetronomeSettings.bpmRange
            message = "Type a tempo between \(Int(r.lowerBound)) and \(Int(r.upperBound)) BPM."
            return
        }
        setTempoHint(bpm)
    }

    /// Back to the tempo Lento finds by itself.
    public func resetTempo() { setTempoHint(nil) }

    public func nudgeClicks(byMs delta: Int) { updateMetronome { $0.nudgeMs += delta } }
    public func resetNudge() { updateMetronome { $0.nudgeMs = 0 } }

    /// Tap along while the track plays. After four steady taps the clicks move to match them;
    /// taps at a clearly different tempo make Lento find the beat again near that tempo.
    public func tapBeat() {
        guard let core = graph.core, isPlaying else {
            message = "Play the track, then tap T along with the beat."
            return
        }
        registerTap(frame: Double(lento_position(core)), at: ProcessInfo.processInfo.systemUptime)
    }

    func registerTap(frame: Double, at time: TimeInterval) {
        guard beats != nil else { return }
        let recent = taps.last.map { time - $0.time <= tapResetSeconds } ?? true
        taps = Array(((recent ? taps : []) + [TapSample(frame: frame, time: time)]).suffix(tapsKept))
        guard taps.count >= tapsNeeded else { return }
        applyTaps(taps.map(\.frame))
    }

    private func applyTaps(_ frames: [Double]) {
        guard let beats, let tapped = BeatGrid.tapTempo(frames, sampleRate: sampleRate) else { return }
        let found = BeatGrid.localBPM(at: frames[frames.count - 1], beats: beats.beats, sampleRate: sampleRate)
        taps = []
        if let found, abs(log2(tapped / found)) <= tapTempoTolerance {
            alignClicks(to: frames, beats: beats.beats)
        } else {
            setTempoHint(tapped) { [weak self] analysis in self?.alignClicks(to: frames, beats: analysis.beats) }
        }
    }

    private func alignClicks(to taps: [Double], beats: [Double]) {
        guard let offset = BeatGrid.tapOffset(taps, beats: beats) else { return }
        let ms = Int((offset / sampleRate * 1000).rounded())
        let before = settings.metronome.nudgeMs
        updateMetronome { $0.nudgeMs = ms }
        let moved = settings.metronome.nudgeMs - before
        guard moved != 0 else { return }
        message = "Clicks moved \(abs(moved)) ms \(moved > 0 ? "later" : "earlier") to match your taps."
    }

    private func retune(by factor: Double) {
        guard let bpm = settings.metronome.tempoHint ?? beats?.bpm, bpm > 0 else { return }
        let target = bpm * factor
        guard MetronomeSettings.bpmRange.contains(target) else {
            message = "That would be \(Int(target.rounded())) BPM, outside what Lento can follow."
            return
        }
        setTempoHint(target)
    }

    private func setTempoHint(_ bpm: Double?, then: (@MainActor (BeatAnalysis) -> Void)? = nil) {
        updateMetronome { $0.tempoHint = bpm; $0.downbeatShift = 0 }
        analyzeBeats(then: then)
    }

    // MARK: Engine plumbing

    func updateMetronome(_ change: (inout MetronomeSettings) -> Void) {
        update { change(&$0.metronome) }
    }

    func resetMetronomeState() {
        beats = nil
        isAnalyzing = false
        taps = []
        pulse = BeatPulse()
        countingIn = false
        lastClickCount = 0
        analysisGeneration += 1
    }

    /// Finds the beats off the main thread. Runs one at a time, so a new track never loads
    /// while the finder is still reading the old one.
    func analyzeBeats(then: (@MainActor (BeatAnalysis) -> Void)? = nil) {
        guard let core = graph.core else { return }
        analysisGeneration += 1
        let generation = analysisGeneration
        let (frames, rate, hint) = (frameCount, sampleRate, settings.metronome.tempoHint)
        let pointer = SendablePointer(core)
        let previous = analysisTask
        isAnalyzing = true
        analysisTask = Task { [weak self] in
            _ = await previous?.value
            let result = await Task.detached(priority: .userInitiated) {
                Result { try BeatDetector.detect(core: pointer.pointer, frameCount: frames, sampleRate: rate, hintBPM: hint) }
            }.value
            guard let self, self.analysisGeneration == generation else { return }
            self.finishAnalysis(result, then: then)
        }
    }

    private func finishAnalysis(_ result: Result<BeatAnalysis, Error>, then: (@MainActor (BeatAnalysis) -> Void)?) {
        isAnalyzing = false
        switch result {
        case .success(let analysis):
            beats = analysis
            pushMetronome()
            if analysis.beats.count < 2 {
                message = "Lento couldn't hear a steady beat here. Play it and tap T along with the beat."
            } else {
                then?(analysis)
            }
        case .failure(let error):
            message = error.localizedDescription
        }
    }

    /// Sends the click schedule, mix and count-in to the engine.
    func pushMetronome() {
        guard let core = graph.core else { return }
        let m = settings.metronome
        let clicks = (m.enabled ? beats : nil).map { BeatGrid.clicks($0, m, sampleRate: sampleRate) } ?? []
        let frames = clicks.map(\.frame)
        let levels = clicks.map(\.level)
        if lento_set_clicks(core, frames, levels, Int64(clicks.count)) != 0 {
            message = "Couldn't set up the metronome clicks."
        }
        lento_set_click_mix(core, m.enabled && m.sound ? Float(m.volume) : 0, m.enabled && m.clickOnly ? 1 : 0)
        lento_set_count_in(core, m.enabled && m.countIn ? Int32(m.beatsPerBar) : 0)
    }

    func tickMetronome(_ core: OpaquePointer) {
        let count = lento_click_count(core)
        if count != lastClickCount {
            lastClickCount = count
            pulse = BeatPulse(count: count, accent: lento_last_click_level(core) == LENTO_CLICK_ACCENT)
        }
        let inCountIn = lento_in_count_in(core) != 0
        if inCountIn != countingIn { countingIn = inCountIn }
    }
}
