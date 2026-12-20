import AVFoundation
import LentoCore

public enum ExportFormat: String, CaseIterable, Sendable {
    case m4a, wav

    public init(url: URL) {
        self = url.pathExtension.lowercased() == "wav" ? .wav : .m4a
    }

    func fileSettings(sampleRate: Double, channels: Int) -> [String: Any] {
        switch self {
        case .wav:
            return [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 24,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        case .m4a:
            return [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 256_000]
        }
    }
}

public struct ExportRequest: Sendable {
    public let start: Int64
    public let end: Int64
    public let speed: Double
    public let semitones: Double
    public let destination: URL

    public init(start: Int64, end: Int64, speed: Double, semitones: Double, destination: URL) {
        self.start = start
        self.end = end
        self.speed = speed
        self.semitones = semitones
        self.destination = destination
    }
}

/// Renders a range of the loaded track offline (best quality) into an audio file.
/// Blocking: call from a background task. The core must stay loaded until it returns.
public enum Exporter {
    public static func run(core: OpaquePointer, sampleRate: Double, channels: Int, request: ExportRequest,
                           progress: @escaping (Double) -> Void, isCancelled: @escaping () -> Bool) throws {
        let format = ExportFormat(url: request.destination)
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)),
              let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 8192) else {
            throw LentoError.export("Couldn't prepare the audio buffer.")
        }
        try? FileManager.default.removeItem(at: request.destination)
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forWriting: request.destination,
                                   settings: format.fileSettings(sampleRate: sampleRate, channels: channels),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw LentoError.export(error.localizedDescription)
        }
        let expected = Double(request.end - request.start) / request.speed
        let sink = Sink(file: file, buffer: buffer, channels: channels, expected: expected,
                        progress: progress, isCancelled: isCancelled)
        let context = Unmanaged.passRetained(sink)
        defer { context.release() }

        let status = lento_export(core, request.start, request.end, request.speed, request.semitones,
                                  { ctx, chunk, frames in
                                      guard let ctx, let chunk else { return 1 }
                                      return Unmanaged<Sink>.fromOpaque(ctx).takeUnretainedValue().write(chunk, Int(frames))
                                  }, context.toOpaque())
        if let failure = sink.failure { throw LentoError.export(failure) }
        if status == 1 {
            try? FileManager.default.removeItem(at: request.destination)
            throw CancellationError()
        }
        guard status == 0 else { throw LentoError.export("The selected range is empty.") }
    }

    private final class Sink {
        let file: AVAudioFile
        let buffer: AVAudioPCMBuffer
        let channels: Int
        let expected: Double
        let progress: (Double) -> Void
        let isCancelled: () -> Bool
        var written = 0
        var reported = 0.0
        var failure: String?

        init(file: AVAudioFile, buffer: AVAudioPCMBuffer, channels: Int, expected: Double,
             progress: @escaping (Double) -> Void, isCancelled: @escaping () -> Bool) {
            self.file = file
            self.buffer = buffer
            self.channels = channels
            self.expected = expected
            self.progress = progress
            self.isCancelled = isCancelled
        }

        func write(_ chunk: UnsafePointer<UnsafePointer<Float>?>, _ frames: Int) -> Int32 {
            if isCancelled() { return 1 }
            guard let dst = buffer.floatChannelData, frames <= Int(buffer.frameCapacity) else {
                failure = "Unexpected chunk size."
                return 1
            }
            for ch in 0..<channels {
                guard let src = chunk[ch] else { failure = "Missing channel data."; return 1 }
                dst[ch].update(from: src, count: frames)
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            do { try file.write(from: buffer) } catch {
                failure = error.localizedDescription
                return 1
            }
            written += frames
            let fraction = min(1, Double(written) / max(1, expected))
            if fraction - reported >= 0.01 || fraction >= 1 {
                reported = fraction
                progress(fraction)
            }
            return 0
        }
    }
}
