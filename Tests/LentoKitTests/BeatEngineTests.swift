import Foundation
import Testing
import LentoCore

/// Beat finding and click timing, checked against synthetic tracks whose beats are known exactly.
struct BeatEngineTests {
    static let rate = 44_100.0

    /// Percussive hits (noise burst with a pitched body) at `times`; every `accentEvery`-th hit
    /// from `accentPhase` gets a low thump, like a bass note on beat 1.
    static func hits(at times: [Double], seconds: Double, accentEvery: Int? = nil, accentPhase: Int = 0) -> [[Float]] {
        let n = Int(rate * seconds)
        var out = [Float](repeating: 0, count: n)
        var seed: UInt32 = 12345
        for (i, t) in times.enumerated() {
            let start = Int(t * rate)
            let accent = accentEvery.map { (i - accentPhase) % $0 == 0 } ?? false
            for k in 0..<Int(rate * 0.12) where start + k < n {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Double(Int32(bitPattern: seed)) / Double(Int32.max)
                let tt = Double(k) / rate
                var v = 0.3 * noise * exp(-tt / 0.01) + 0.3 * sin(2 * .pi * 660 * tt) * exp(-tt / 0.04)
                if accent { v += 0.6 * sin(2 * .pi * 70 * tt) * exp(-tt / 0.06) }
                out[start + k] += Float(v)
            }
        }
        return [out, out]
    }

    static func steadyBeats(bpm: Double, from: Double, to: Double) -> [Double] {
        stride(from: from, to: to, by: 60 / bpm).map { $0 }
    }

    /// Beat times for a tempo that ramps linearly from `bpm0` to `bpm1` over `seconds`.
    static func rampBeats(bpm0: Double, bpm1: Double, seconds: Double) -> [Double] {
        var t = 1.0, times: [Double] = []
        while t < seconds - 1 {
            times.append(t)
            t += 60 / (bpm0 + (bpm1 - bpm0) * t / seconds)
        }
        return times
    }

    static func detect(_ audio: [[Float]], hint: Double = 0) throws -> (beats: [Double], strengths: [Float], bpm: Double) {
        let core = try CoreEngineTests.makeCore(audio)
        defer { lento_destroy(core) }
        let max = 4_000
        var beats = [Double](repeating: 0, count: max)
        var strengths = [Float](repeating: 0, count: max)
        var bpm = 0.0
        let n = lento_detect_beats(core, hint, &beats, &strengths, Int64(max), &bpm)
        try #require(n >= 0)
        return (Array(beats.prefix(Int(n))).map { $0 / rate }, Array(strengths.prefix(Int(n))), bpm)
    }

    /// Fraction of `truth` beats with a detected beat within `tolerance` seconds.
    static func hitRate(_ found: [Double], _ truth: [Double], tolerance: Double) -> Double {
        let matched = truth.filter { t in found.contains { abs($0 - t) <= tolerance } }
        return Double(matched.count) / Double(max(1, truth.count))
    }

    @Test func steadyTempoIsFoundOnTheBeat() throws {
        let truth = Self.steadyBeats(bpm: 100, from: 1, to: 29)
        let r = try Self.detect(Self.hits(at: truth, seconds: 30))
        #expect(abs(r.bpm - 100) < 2)
        #expect(Self.hitRate(r.beats, truth, tolerance: 0.03) > 0.9)
    }

    @Test func followsAnAccelerando() throws {
        let truth = Self.rampBeats(bpm0: 80, bpm1: 120, seconds: 45)
        let r = try Self.detect(Self.hits(at: truth, seconds: 45))
        #expect(Self.hitRate(r.beats, truth, tolerance: 0.04) > 0.85)
    }

    @Test func hintDoublesAndHalves() throws {
        let audio = Self.hits(at: Self.steadyBeats(bpm: 100, from: 1, to: 29), seconds: 30)
        let doubled = try Self.detect(audio, hint: 200)
        let halved = try Self.detect(audio, hint: 50)
        #expect(abs(doubled.bpm - 200) < 6, "doubled \(doubled.bpm) with \(doubled.beats.count) beats")
        #expect(abs(halved.bpm - 50) < 2, "halved \(halved.bpm)")
    }

    @Test func accentedBeatsAreStronger() throws {
        let truth = Self.steadyBeats(bpm: 96, from: 1, to: 25)
        let r = try Self.detect(Self.hits(at: truth, seconds: 26, accentEvery: 4, accentPhase: 1))
        var accented: [Float] = [], plain: [Float] = []
        for (b, s) in zip(r.beats, r.strengths) {
            guard let i = truth.firstIndex(where: { abs($0 - b) < 0.04 }) else { continue }
            if (i - 1) % 4 == 0 { accented.append(s) } else { plain.append(s) }
        }
        let mean = { (v: [Float]) in v.reduce(0, +) / Float(max(1, v.count)) }
        #expect(mean(accented) > 2 * mean(plain))
    }

    /// Bowed-string-like line: a new pitch on each beat, 40 ms attack, 5.5 Hz vibrato, no
    /// percussive noise, under a tempo that swells from 72 to 88 and back (rubato).
    @Test func findsBeatsInLegatoNotesWithVibrato() throws {
        var truth: [Double] = []
        var t = 1.0
        while t < 39 {
            truth.append(t)
            let bpm = 80 + 8 * sin(2 * .pi * t / 20)
            t += 60 / bpm
        }
        let n = Int(Self.rate * 40)
        var out = [Float](repeating: 0, count: n)
        let scale = [130.8, 146.8, 164.8, 174.6, 196.0, 220.0, 246.9, 261.6]
        var phase = 0.0
        for (i, start) in truth.enumerated() {
            let end = i + 1 < truth.count ? truth[i + 1] : start + 0.7
            let f0 = scale[(i * 3) % scale.count]
            for k in Int(start * Self.rate)..<min(n, Int(end * Self.rate)) {
                let tt = Double(k) / Self.rate - start
                let f = f0 * pow(2, 0.2 / 12 * sin(2 * .pi * 5.5 * tt))
                phase += 2 * .pi * f / Self.rate
                let env = min(1, tt / 0.04) * (0.6 + 0.4 * exp(-tt / 0.3))
                out[k] = Float(0.3 * env * (sin(phase) + 0.5 * sin(2 * phase) + 0.25 * sin(3 * phase)))
            }
        }
        let r = try Self.detect([out])
        #expect(Self.hitRate(r.beats, truth, tolerance: 0.06) > 0.8, "bpm \(r.bpm), \(r.beats.count) beats")
    }

    @Test func silenceHasNoBeats() throws {
        let r = try Self.detect([[Float](repeating: 0, count: 44_100 * 5)])
        #expect(r.beats.isEmpty)
        #expect(r.bpm == 0)
    }

    // MARK: Clicks

    static func onsets(_ samples: [Float], threshold: Float = 0.02, gap: Int = 2_000) -> [Int] {
        var result: [Int] = []
        for (i, v) in samples.enumerated() where abs(v) > threshold {
            if let last = result.last, i - last < gap { continue }
            result.append(i)
        }
        return result
    }

    static func setClicks(_ core: OpaquePointer, seconds: [Double], levels: [UInt8]? = nil) {
        let frames = seconds.map { $0 * rate }
        let lv = levels ?? Array(repeating: UInt8(LENTO_CLICK_BEAT), count: frames.count)
        #expect(lento_set_clicks(core, frames, lv, Int64(frames.count)) == 0)
    }

    @Test func clicksLandOnSourceTimeAtHalfSpeed() throws {
        let core = try CoreEngineTests.makeCore([[Float](repeating: 0, count: 44_100 * 4)])
        defer { lento_destroy(core) }
        Self.setClicks(core, seconds: [1.0, 1.5])
        lento_set_click_mix(core, 1, 0)
        lento_set_speed(core, 0.5)
        lento_set_playing(core, 1)
        let out = CoreEngineTests.render(core, seconds: 3.5, channels: 1)
        let found = Self.onsets(out)
        #expect(found.count == 2)
        #expect(abs(found[0] - 88_200) <= 8)   // 1.0 s of source = 2.0 s of output
        #expect(abs(found[1] - 132_300) <= 8)  // 1.5 s of source = 3.0 s of output
        #expect(lento_click_count(core) == 2)
    }

    @Test func countInPlaysABarThenTheMusic() throws {
        let tone = (0..<44_100 * 6).map { Float(0.1 * sin(2 * .pi * 110 * Double($0) / 44_100)) }
        let core = try CoreEngineTests.makeCore([tone])
        defer { lento_destroy(core) }
        Self.setClicks(core, seconds: Self.steadyBeats(bpm: 120, from: 0.5, to: 5.6))
        lento_set_click_mix(core, 1, 0)
        lento_set_count_in(core, 4)
        lento_seek(core, Int64(0.5 * Self.rate))
        lento_set_playing(core, 1)

        let early = CoreEngineTests.render(core, seconds: 0.4, channels: 1)
        #expect(lento_in_count_in(core) == 1)
        let rest = CoreEngineTests.render(core, seconds: 2.4, channels: 1)
        let out = early + rest
        // Between count-in clicks the recording is silent...
        let gap = out[Int(0.2 * Self.rate)..<Int(0.45 * Self.rate)]
        #expect(gap.allSatisfy { abs($0) < 1e-6 })
        // ...and it plays once the bar is over (2.0 s = 4 beats at 120 BPM).
        let after = out[Int(2.2 * Self.rate)..<Int(2.4 * Self.rate)]
        #expect(after.contains { abs($0) > 0.05 })
        let clicks = Self.onsets(out, threshold: 0.2, gap: 4_000).map { Double($0) / Self.rate }
        let expected = [0.0, 0.5, 1.0, 1.5, 2.0, 2.5]
        #expect(clicks.count >= expected.count)
        for (c, e) in zip(clicks, expected) { #expect(abs(c - e) < 0.01) }
    }

    @Test func clickOnlyMutesTheRecording() throws {
        let tone = (0..<44_100 * 2).map { Float(0.3 * sin(2 * .pi * 220 * Double($0) / 44_100)) }
        let core = try CoreEngineTests.makeCore([tone])
        defer { lento_destroy(core) }
        lento_set_click_mix(core, 1, 1)
        lento_set_playing(core, 1)
        #expect(CoreEngineTests.render(core, seconds: 1, channels: 1).allSatisfy { $0 == 0 })
    }

    @Test func loopWithCountInStopsAtBThenCountsBackIn() throws {
        let core = try CoreEngineTests.makeCore([[Float](repeating: 0, count: 44_100 * 4)])
        defer { lento_destroy(core) }
        Self.setClicks(core, seconds: Self.steadyBeats(bpm: 120, from: 0, to: 4))
        lento_set_count_in(core, 2)
        lento_set_loop(core, Int64(Self.rate), Int64(2 * Self.rate), 1)
        lento_seek(core, Int64(Self.rate))
        lento_set_playing(core, 1)
        _ = CoreEngineTests.render(core, seconds: 2.2, channels: 1)  // 1 s count-in + 1 s of A..B
        #expect(lento_loop_passes(core) == 1)
        #expect(lento_in_count_in(core) == 1)
        #expect(lento_position(core) == Int64(Self.rate))
    }

    @Test func rejectsBadClickSchedules() throws {
        let core = try CoreEngineTests.makeCore([[Float](repeating: 0, count: 1_000)])
        defer { lento_destroy(core) }
        #expect(lento_set_clicks(core, [2, 1], [1, 1], 2) == -1)   // not sorted
        #expect(lento_set_clicks(core, [1], [7], 1) == -1)        // bad level
        #expect(lento_set_clicks(core, nil, nil, 0) == 0)         // clearing is fine
    }
}
