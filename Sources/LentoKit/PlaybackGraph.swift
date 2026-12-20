import AVFoundation
import LentoCore

/// Owns the C++ core for one loaded track and the AVAudioEngine that plays it.
/// Use from the main thread; the core itself handles the audio thread.
public final class PlaybackGraph {
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private var renderPointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?
    public private(set) var core: OpaquePointer?
    public private(set) var sampleRate: Double = 44_100
    public private(set) var channelCount = 2

    public init() {}

    deinit { teardown() }

    public func load(_ audio: DecodedAudio) throws {
        teardown()
        guard let core = lento_create(audio.sampleRate, Int32(audio.channelCount)) else {
            throw LentoError.engine("Unsupported format (\(Int(audio.sampleRate)) Hz, \(audio.channelCount) channels).")
        }
        guard let data = audio.buffer.floatChannelData else {
            lento_destroy(core)
            throw LentoError.unreadable("No sample data.")
        }
        let planes: [UnsafePointer<Float>?] = (0..<audio.channelCount).map { UnsafePointer(data[$0]) }
        let status = planes.withUnsafeBufferPointer { lento_load(core, $0.baseAddress, audio.frameCount) }
        guard status == 0 else {
            lento_destroy(core)
            throw LentoError.unreadable("Not enough memory for this track.")
        }
        self.core = core
        sampleRate = audio.sampleRate
        channelCount = audio.channelCount
        try attachNode(for: core)
    }

    private func attachNode(for core: OpaquePointer) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channelCount)) else {
            throw LentoError.engine("Couldn't describe the audio format.")
        }
        let channels = channelCount
        let pointers = UnsafeMutablePointer<UnsafeMutablePointer<Float>?>.allocate(capacity: channels)
        pointers.initialize(repeating: nil, count: channels)
        renderPointers = pointers
        let node = AVAudioSourceNode(format: format) { isSilence, _, frameCount, bufferList in
            let list = UnsafeMutableAudioBufferListPointer(bufferList)
            guard list.count >= channels else { return kAudioUnitErr_InvalidParameter }
            for ch in 0..<channels { pointers[ch] = list[ch].mData?.assumingMemoryBound(to: Float.self) }
            lento_render(core, pointers, Int32(frameCount))
            isSilence.pointee = ObjCBool(lento_is_playing(core) == 0)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        self.node = node
        engine.prepare()
    }

    /// Starts or pauses output. The engine is paused too, so an idle app costs no CPU.
    public func setPlaying(_ playing: Bool) throws {
        guard let core else { return }
        lento_set_playing(core, playing ? 1 : 0)
        if playing, !engine.isRunning {
            do { try engine.start() } catch {
                lento_set_playing(core, 0)
                throw LentoError.engine(error.localizedDescription)
            }
        } else if !playing, engine.isRunning {
            engine.pause()
        }
    }

    public func pauseEngineIfIdle() {
        if let core, lento_is_playing(core) == 0, engine.isRunning { engine.pause() }
    }

    private func teardown() {
        if engine.isRunning { engine.stop() }
        if let node {
            engine.detach(node)
            self.node = nil
        }
        renderPointers?.deallocate()
        renderPointers = nil
        if let core {
            lento_destroy(core)
            self.core = nil
        }
    }
}
