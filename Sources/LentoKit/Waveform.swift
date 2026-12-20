import Accelerate
import AVFoundation

public enum Waveform {
    /// Peak level (0...1) per bucket across all channels, normalised so the loudest bucket is 1.
    public static func peaks(of buffer: AVAudioPCMBuffer, buckets: Int = 1600) -> [Float] {
        guard let data = buffer.floatChannelData, buckets > 0 else { return [] }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        return peaks(frames: frames, buckets: buckets) { start, count in
            (0..<channels).reduce(Float(0)) { best, ch in
                var m: Float = 0
                vDSP_maxmgv(data[ch] + start, 1, &m, vDSP_Length(count))
                return max(best, m)
            }
        }
    }

    /// Bucketing shared with tests: `level(start, count)` returns the peak of that span.
    static func peaks(frames: Int, buckets: Int, level: (Int, Int) -> Float) -> [Float] {
        guard frames > 0, buckets > 0 else { return [] }
        let count = min(buckets, frames)
        let raw = (0..<count).map { i -> Float in
            let start = i * frames / count
            let end = (i + 1) * frames / count
            return level(start, max(1, end - start))
        }
        let top = raw.max() ?? 0
        return top > 0 ? raw.map { $0 / top } : raw
    }
}

public enum TimeFormat {
    /// "m:ss.t" for a frame position, e.g. 83.45 s -> "1:23.4".
    public static func clock(frames: Int64, sampleRate: Double) -> String {
        guard sampleRate > 0 else { return "0:00.0" }
        let tenths = Int64((Double(max(0, frames)) / sampleRate * 10).rounded(.down))
        let minutes = tenths / 600
        let seconds = (tenths / 10) % 60
        return String(format: "%d:%02d.%d", minutes, seconds, tenths % 10)
    }

    /// Concert A heard after a pitch shift, e.g. +12 cents -> "A = 443.1 Hz".
    public static func concertA(semitones: Double, reference: Double = 440) -> String {
        String(format: "A = %.1f Hz", reference * pow(2, semitones / 12))
    }
}
