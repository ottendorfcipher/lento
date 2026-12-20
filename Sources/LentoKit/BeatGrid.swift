import Foundation
import LentoCore

/// Beats found in a track, in source frames.
public struct BeatAnalysis: Equatable, Sendable {
    public let beats: [Double]
    /// Bass level at each beat; bar lines usually fall on the strongest.
    public let strengths: [Float]
    public let bpm: Double

    public init(beats: [Double], strengths: [Float], bpm: Double) {
        self.beats = beats
        self.strengths = strengths
        self.bpm = bpm
    }
}

public struct Click: Equatable, Sendable {
    public let frame: Double
    public let level: UInt8
}

/// Where the playhead sits in the bar.
public struct BarPosition: Equatable, Sendable {
    /// 1-based; 0 for a pickup before the first beat 1.
    public let bar: Int
    /// 1-based beat within the bar.
    public let beat: Int
}

/// Pure functions from a beat analysis plus the user's metronome choices to clicks and readouts.
public enum BeatGrid {
    /// Index (0..<beatsPerBar) of the beat phase with the most bass: the likeliest beat 1.
    public static func downbeatPhase(strengths: [Float], beatsPerBar: Int) -> Int {
        guard beatsPerBar > 1, !strengths.isEmpty else { return 0 }
        var sums = [Float](repeating: 0, count: beatsPerBar)
        var counts = [Int](repeating: 0, count: beatsPerBar)
        for (i, s) in strengths.enumerated() {
            sums[i % beatsPerBar] += s
            counts[i % beatsPerBar] += 1
        }
        let means = zip(sums, counts).map { $1 > 0 ? $0 / Float($1) : 0 }
        return means.indices.max { means[$0] < means[$1] } ?? 0
    }

    /// Beat 1's phase after the user's shift.
    public static func phase(_ analysis: BeatAnalysis, _ m: MetronomeSettings) -> Int {
        let guess = downbeatPhase(strengths: analysis.strengths, beatsPerBar: m.beatsPerBar)
        return positiveMod(guess + m.downbeatShift, m.beatsPerBar)
    }

    /// Every click to play: beats (accented on beat 1) plus evenly spaced subdivisions,
    /// all moved by the nudge. Sorted by frame.
    public static func clicks(_ analysis: BeatAnalysis, _ m: MetronomeSettings, sampleRate: Double) -> [Click] {
        let beats = analysis.beats
        guard !beats.isEmpty else { return [] }
        let p = phase(analysis, m)
        let nudge = Double(m.nudgeMs) / 1000 * sampleRate
        var out: [Click] = []
        out.reserveCapacity(beats.count * m.subdivision)
        for (i, b) in beats.enumerated() {
            let accent = positiveMod(i - p, m.beatsPerBar) == 0 && m.beatsPerBar > 1
            out.append(Click(frame: b + nudge, level: UInt8(accent ? LENTO_CLICK_ACCENT : LENTO_CLICK_BEAT)))
            guard m.subdivision > 1, i + 1 < beats.count else { continue }
            let step = (beats[i + 1] - b) / Double(m.subdivision)
            for k in 1..<m.subdivision {
                out.append(Click(frame: b + step * Double(k) + nudge, level: UInt8(LENTO_CLICK_SUBDIVISION)))
            }
        }
        return out.filter { $0.frame >= 0 }
    }

    /// Bar and beat at `frame`, or nil before the first beat or with no beats.
    public static func barPosition(at frame: Double, _ analysis: BeatAnalysis, _ m: MetronomeSettings) -> BarPosition? {
        guard let i = lastIndex(atOrBefore: frame, in: analysis.beats) else { return nil }
        let p = phase(analysis, m)
        let fromFirstDownbeat = i - p
        let bar = fromFirstDownbeat < 0 ? 0 : fromFirstDownbeat / m.beatsPerBar + 1
        return BarPosition(bar: bar, beat: positiveMod(fromFirstDownbeat, m.beatsPerBar) + 1)
    }

    /// Tempo around `frame` (from the neighbouring beat gaps), in beats per minute.
    public static func localBPM(at frame: Double, beats: [Double], sampleRate: Double) -> Double? {
        guard beats.count >= 2 else { return nil }
        let i = min(max(lastIndex(atOrBefore: frame, in: beats) ?? 0, 0), beats.count - 2)
        let lo = max(0, i - 1), hi = min(beats.count - 1, i + 2)
        let gap = (beats[hi] - beats[lo]) / Double(hi - lo)
        return gap > 0 ? 60 * sampleRate / gap : nil
    }

    /// Tempo from tapped source frames: needs 4+ taps with steady gaps (within 25% of the median).
    public static func tapTempo(_ taps: [Double], sampleRate: Double) -> Double? {
        guard taps.count >= 4 else { return nil }
        let gaps = zip(taps.dropFirst(), taps).map { $0 - $1 }
        guard gaps.allSatisfy({ $0 > 0 }) else { return nil }
        let median = gaps.sorted()[gaps.count / 2]
        guard gaps.allSatisfy({ abs($0 - median) <= 0.25 * median }) else { return nil }
        return 60 * sampleRate / median
    }

    /// Median distance (frames) from the beats to the taps, positive when the taps come later.
    public static func tapOffset(_ taps: [Double], beats: [Double]) -> Double? {
        guard !taps.isEmpty, !beats.isEmpty else { return nil }
        let diffs = taps.map { tap -> Double in
            let i = lastIndex(atOrBefore: tap, in: beats) ?? 0
            let candidates = [beats[i], beats[min(i + 1, beats.count - 1)]]
            let nearest = candidates.min { abs($0 - tap) < abs($1 - tap) } ?? beats[i]
            return tap - nearest
        }
        return diffs.sorted()[diffs.count / 2]
    }

    static func lastIndex(atOrBefore frame: Double, in beats: [Double]) -> Int? {
        var lo = 0, hi = beats.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if beats[mid] <= frame { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    static func positiveMod(_ a: Int, _ n: Int) -> Int {
        guard n > 0 else { return 0 }
        return ((a % n) + n) % n
    }
}

public enum BeatDetector {
    /// Runs the engine's beat finder. Blocking: call from a background task while the core
    /// stays loaded.
    public static func detect(core: OpaquePointer, frameCount: Int64, sampleRate: Double, hintBPM: Double?) throws -> BeatAnalysis {
        let capacity = Int(Double(frameCount) / sampleRate * 10) + 16  // up to 600 BPM
        var beats = [Double](repeating: 0, count: capacity)
        var strengths = [Float](repeating: 0, count: capacity)
        var bpm = 0.0
        let n = lento_detect_beats(core, hintBPM ?? 0, &beats, &strengths, Int64(capacity), &bpm)
        guard n >= 0 else { throw LentoError.engine("Couldn't analyse the beat of this track.") }
        return BeatAnalysis(beats: Array(beats.prefix(Int(n))), strengths: Array(strengths.prefix(Int(n))), bpm: bpm)
    }
}
