import AVFoundation
import Foundation
import Testing
@testable import LentoKit
import LentoCore

/// Writes planar samples as a 16-bit WAV file.
func writeSamples(_ planes: [[Float]], to url: URL, rate: Double = 44_100) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(planes.count)))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(planes[0].count)))
    buffer.frameLength = AVAudioFrameCount(planes[0].count)
    for (ch, plane) in planes.enumerated() {
        plane.withUnsafeBufferPointer { buffer.floatChannelData![ch].update(from: $0.baseAddress!, count: plane.count) }
    }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                   AVNumberOfChannelsKey: planes.count, AVLinearPCMBitDepthKey: 16]
    try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
}

struct BeatGridTests {
    static let rate = 1_000.0
    /// Eight bars of 4/4 at 60 BPM (one beat per 1000 frames); the bass is on index 1, 5, 9...
    static let analysis = BeatAnalysis(
        beats: (0..<32).map { Double($0) * 1_000 + 500 },
        strengths: (0..<32).map { $0 % 4 == 1 ? 1.0 : 0.2 },
        bpm: 60)

    func settings(_ edit: (inout MetronomeSettings) -> Void = { _ in }) -> MetronomeSettings {
        var m = MetronomeSettings()
        m.enabled = true
        edit(&m)
        return m.clamped()
    }

    @Test func guessesBeatOneFromTheBass() {
        #expect(BeatGrid.downbeatPhase(strengths: Self.analysis.strengths, beatsPerBar: 4) == 1)
        #expect(BeatGrid.downbeatPhase(strengths: [], beatsPerBar: 4) == 0)
        #expect(BeatGrid.downbeatPhase(strengths: [1, 2], beatsPerBar: 1) == 0)
    }

    @Test func accentsBeatOneAndHonoursTheShift() {
        let clicks = BeatGrid.clicks(Self.analysis, settings(), sampleRate: Self.rate)
        #expect(clicks.count == 32)
        #expect(clicks.filter { $0.level == UInt8(LENTO_CLICK_ACCENT) }.map(\.frame).prefix(2) == [1_500, 5_500])
        let shifted = BeatGrid.clicks(Self.analysis, settings { $0.downbeatShift = -1 }, sampleRate: Self.rate)
        #expect(shifted.first { $0.level == UInt8(LENTO_CLICK_ACCENT) }?.frame == 500)
    }

    @Test func subdividesEvenlyAndNudges() {
        let clicks = BeatGrid.clicks(Self.analysis, settings { $0.subdivision = 3; $0.nudgeMs = 100 }, sampleRate: Self.rate)
        let expected: [Double] = [600, 933.333, 1_266.667, 1_600]
        #expect(zip(clicks.prefix(4).map(\.frame), expected).allSatisfy { abs($0 - $1) < 0.01 })
        #expect(clicks[1].level == UInt8(LENTO_CLICK_SUBDIVISION))
        #expect(clicks.count == 32 + 31 * 2)  // no subdivisions after the last beat
    }

    @Test func dropsClicksNudgedBeforeTheStart() {
        let clicks = BeatGrid.clicks(Self.analysis, settings { $0.nudgeMs = -500 }, sampleRate: Self.rate)
        #expect(clicks.first?.frame == 0)
        let early = BeatAnalysis(beats: [200, 1_200, 2_200], strengths: [1, 1, 1], bpm: 60)
        let kept = BeatGrid.clicks(early, settings { $0.nudgeMs = -300 }, sampleRate: Self.rate)
        #expect(kept.map(\.frame) == [900, 1_900])
    }

    @Test func readsBarAndBeat() {
        let m = settings()
        #expect(BeatGrid.barPosition(at: 100, Self.analysis, m) == nil)
        #expect(BeatGrid.barPosition(at: 600, Self.analysis, m) == BarPosition(bar: 0, beat: 4))  // pickup
        #expect(BeatGrid.barPosition(at: 1_500, Self.analysis, m) == BarPosition(bar: 1, beat: 1))
        #expect(BeatGrid.barPosition(at: 7_000, Self.analysis, m) == BarPosition(bar: 2, beat: 2))
    }

    @Test func localTempoFollowsGaps() {
        let beats: [Double] = [0, 1_000, 2_000, 2_500, 3_000, 3_500]
        #expect(BeatGrid.localBPM(at: 500, beats: beats, sampleRate: Self.rate) == 60)
        #expect(BeatGrid.localBPM(at: 3_400, beats: beats, sampleRate: Self.rate) == 120)
        #expect(BeatGrid.localBPM(at: 0, beats: [5], sampleRate: Self.rate) == nil)
    }

    @Test func tapTempoNeedsSteadyTaps() {
        #expect(BeatGrid.tapTempo([0, 500, 1_000, 1_500], sampleRate: Self.rate) == 120)
        #expect(BeatGrid.tapTempo([0, 500, 1_000], sampleRate: Self.rate) == nil)
        #expect(BeatGrid.tapTempo([0, 500, 1_400, 1_500], sampleRate: Self.rate) == nil)
    }

    @Test func tapOffsetIsTheMedianDistance() {
        let beats: [Double] = [0, 1_000, 2_000, 3_000, 4_000]
        #expect(BeatGrid.tapOffset([1_040, 2_030, 3_050, 3_990], beats: beats) == 40)
        #expect(BeatGrid.tapOffset([960, 1_970], beats: beats) == -30)
        #expect(BeatGrid.tapOffset([], beats: beats) == nil)
    }

    @Test func settingsClampAndDecodeOldFiles() throws {
        let wild = settings { $0.beatsPerBar = 40; $0.subdivision = 5; $0.volume = 3; $0.nudgeMs = 9_000; $0.tempoHint = .infinity }
        #expect(wild.beatsPerBar == 12)
        #expect(wild.subdivision == 1)
        #expect(wild.volume == 1)
        #expect(wild.nudgeMs == 500)
        #expect(wild.tempoHint == nil)

        // A file saved before the metronome existed keeps its other settings.
        let old = #"{"speed":0.7,"semitones":2,"cents":0,"loopEnabled":false,"markers":[],"stepUp":{"enabled":false,"stepPercent":5,"targetPercent":100}}"#
        let decoded = try JSONDecoder().decode(TrackSettings.self, from: Data(old.utf8))
        #expect(decoded.speed == 0.7)
        #expect(decoded.semitones == 2)
        #expect(decoded.metronome == MetronomeSettings())
    }
}

@MainActor
struct MetronomeSessionTests {
    /// 20 s of percussive hits at 100 BPM, bass on every fourth starting with the second hit.
    func openGroove() async throws -> PracticeSession {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("groove.wav")
        let times = BeatEngineTests.steadyBeats(bpm: 100, from: 1, to: 19)
        try writeSamples(BeatEngineTests.hits(at: times, seconds: 20, accentEvery: 4, accentPhase: 1), to: url)
        let s = PracticeSession(store: SettingsStore(directory: dir.appendingPathComponent("store")))
        await s.open(url)
        #expect(s.message == nil)
        return s
    }

    func analysed(_ s: PracticeSession) async { await s.analysisTask?.value }

    @Test func findsTheBeatWhenSwitchedOn() async throws {
        let s = try await openGroove()
        #expect(s.beats == nil)
        s.setMetronomeEnabled(true)
        #expect(s.isAnalyzing)
        await analysed(s)
        #expect(!s.isAnalyzing)
        let beats = try #require(s.beats)
        #expect(abs(beats.bpm - 100) < 2)
        s.seek(to: Int64(1.62 * s.sampleRate))  // the second hit: the first with a bass note
        #expect(s.barPosition?.beat == 1)
        #expect(!s.barLines.isEmpty)
    }

    @Test func halveDoubleAndTypedTempo() async throws {
        let s = try await openGroove()
        s.setMetronomeEnabled(true)
        await analysed(s)
        s.halveTempo()
        await analysed(s)
        #expect(abs((s.beats?.bpm ?? 0) - 50) < 2)
        s.doubleTempo()
        await analysed(s)
        #expect(abs((s.beats?.bpm ?? 0) - 100) < 3)
        s.setTempo(500)
        #expect(s.message != nil)
        s.resetTempo()
        await analysed(s)
        #expect(s.metronome.tempoHint == nil)
    }

    @Test func steadyTapsMoveTheClicks() async throws {
        let s = try await openGroove()
        s.setMetronomeEnabled(true)
        await analysed(s)
        let beats = try #require(s.beats?.beats)
        let late = 0.03 * s.sampleRate  // tapping 30 ms after every beat
        for (i, b) in beats[4..<8].enumerated() { s.registerTap(frame: b + late, at: Double(i) * 0.6) }
        #expect(abs(s.metronome.nudgeMs - 30) <= 1)
        #expect(s.message?.contains("later") == true)
    }

    @Test func tapsAtDoubleTempoReFindTheBeat() async throws {
        let s = try await openGroove()
        s.setMetronomeEnabled(true)
        await analysed(s)
        let half = 0.3 * s.sampleRate
        for i in 0..<5 { s.registerTap(frame: s.sampleRate + Double(i) * half, at: Double(i) * 0.3) }
        #expect(abs((s.metronome.tempoHint ?? 0) - 200) < 1)
        await analysed(s)
        #expect(abs((s.beats?.bpm ?? 0) - 200) < 6)
    }

    @Test func meterAndBeatOneChoicesPersist() async throws {
        let s = try await openGroove()
        s.setMetronomeEnabled(true)
        await analysed(s)
        s.setBeatsPerBar(3)
        s.seek(to: Int64(1.0 * s.sampleRate))
        s.makeBeatOneHere()
        #expect(s.barPosition == BarPosition(bar: 1, beat: 1))
        s.setCountIn(true)
        s.setSubdivision(2)
        s.saveNow()
        let url = try #require(s.fileURL)
        await s.open(url)
        #expect(s.metronome.beatsPerBar == 3)
        #expect(s.metronome.countIn)
        #expect(s.metronome.subdivision == 2)
        await analysed(s)  // switched on, so the beat is found again on open
        s.seek(to: Int64(1.0 * s.sampleRate))
        #expect(s.barPosition == BarPosition(bar: 1, beat: 1))
    }

    @Test func tappingWhileStoppedExplains() async throws {
        let s = try await openGroove()
        s.tapBeat()
        #expect(s.message != nil)
    }
}
