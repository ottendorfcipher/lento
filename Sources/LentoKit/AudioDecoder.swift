import AVFoundation

/// A whole track decoded into memory as planar 32-bit float (at most two channels).
public struct DecodedAudio: @unchecked Sendable {
    public let url: URL
    public let buffer: AVAudioPCMBuffer
    public var sampleRate: Double { buffer.format.sampleRate }
    public var channelCount: Int { Int(buffer.format.channelCount) }
    public var frameCount: Int64 { Int64(buffer.frameLength) }
    public var title: String { url.deletingPathExtension().lastPathComponent }
}

public enum LentoError: LocalizedError, Equatable {
    case unreadable(String)
    case empty
    case engine(String)
    case export(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let why): return "Couldn't open that file. \(why)"
        case .empty: return "That file has no audio in it."
        case .engine(let why): return "Audio output problem: \(why)"
        case .export(let why): return "Export failed: \(why)"
        }
    }
}

public enum AudioDecoder {
    /// Extensions offered in the Open panel; anything Core Audio can read also works by drag and drop.
    public static let fileExtensions = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "alac", "mp4"]

    /// Reads the file fully. Files with more than two channels keep their first two (left, right).
    public static func decode(_ url: URL) throws -> DecodedAudio {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw LentoError.unreadable(error.localizedDescription)
        }
        guard file.length > 0, file.length < Int64(UInt32.max) else { throw LentoError.empty }
        let source = file.processingFormat
        guard let full = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw LentoError.unreadable("Not enough memory for this track.")
        }
        do {
            try file.read(into: full)
        } catch {
            throw LentoError.unreadable(error.localizedDescription)
        }
        guard full.frameLength > 0 else { throw LentoError.empty }
        return DecodedAudio(url: url, buffer: try firstTwoChannels(of: full))
    }

    private static func firstTwoChannels(of buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        let channels = Int(buffer.format.channelCount)
        guard channels > 2 else { return buffer }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 2),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let src = buffer.floatChannelData, let dst = out.floatChannelData else {
            throw LentoError.unreadable("Couldn't reduce \(channels) channels to stereo.")
        }
        let n = Int(buffer.frameLength)
        for ch in 0..<2 { dst[ch].update(from: src[ch], count: n) }
        out.frameLength = buffer.frameLength
        return out
    }
}
