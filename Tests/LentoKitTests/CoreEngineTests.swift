import Foundation
import Testing
import LentoCore

/// Drives the C++ core directly with a sine wave and checks speed, pitch, looping and export by
/// measuring the output, so nothing here depends on listening.
struct CoreEngineTests {
    static let rate = 44_100.0

    static func sine(hz: Double, seconds: Double, channels: Int = 2) -> [[Float]] {
        let n = Int(rate * seconds)
        let wave = (0..<n).map { Float(0.5 * sin(2 * Double.pi * hz * Double($0) / rate)) }
        return Array(repeating: wave, count: channels)
    }

    static func makeCore(_ audio: [[Float]]) throws -> OpaquePointer {
        let core = try #require(lento_create(rate, Int32(audio.count)))
        let status = withPlanarPointers(audio) { lento_load(core, $0, Int64(audio[0].count)) }
        #expect(status == 0)
        return core
    }

    static func render(_ core: OpaquePointer, seconds: Double, channels: Int = 2) -> [Float] {
        let block = 512
        var left: [Float] = []
        var bufs = (0..<channels).map { _ in [Float](repeating: 0, count: block) }
        for _ in 0..<Int(rate * seconds) / block {
            withMutablePlanarPointers(&bufs) { lento_render(core, $0, Int32(block)) }
            left += bufs[0]
        }
        return left
    }

    /// Frequency estimate from rising zero crossings, skipping the first 0.25 s.
    static func frequency(_ samples: [Float]) -> Double {
        let skip = Int(rate / 4)
        guard samples.count > skip + 2 else { return 0 }
        var crossings = 0
        for i in (skip + 1)..<samples.count where samples[i - 1] < 0 && samples[i] >= 0 { crossings += 1 }
        return Double(crossings) / (Double(samples.count - skip) / rate)
    }

    @Test func slowingKeepsPitchAndAdvancesAtHalfRate() throws {
        let core = try Self.makeCore(Self.sine(hz: 440, seconds: 6))
        defer { lento_destroy(core) }
        lento_set_speed(core, 0.5)
        lento_set_playing(core, 1)
        let out = Self.render(core, seconds: 4)
        #expect(abs(Self.frequency(out) - 440) < 440 * 0.02)
        let pos = Double(lento_position(core)) / Self.rate
        #expect(abs(pos - 2.0) < 0.05)
    }

    @Test func octaveShiftDoublesFrequency() throws {
        let core = try Self.makeCore(Self.sine(hz: 220, seconds: 4))
        defer { lento_destroy(core) }
        lento_set_pitch(core, 12)
        lento_set_playing(core, 1)
        let out = Self.render(core, seconds: 2)
        #expect(abs(Self.frequency(out) - 440) < 440 * 0.02)
    }

    @Test func centsShiftMovesFrequencySlightly() throws {
        let core = try Self.makeCore(Self.sine(hz: 440, seconds: 4))
        defer { lento_destroy(core) }
        lento_set_pitch(core, 0.5)  // +50 cents -> 452.9 Hz
        lento_set_playing(core, 1)
        let out = Self.render(core, seconds: 3)
        #expect(abs(Self.frequency(out) - 452.9) < 3)
    }

    @Test func loopStaysInsideRegionAndCountsPasses() throws {
        let core = try Self.makeCore(Self.sine(hz: 440, seconds: 5))
        defer { lento_destroy(core) }
        let a = Int64(Self.rate * 1.0), b = Int64(Self.rate * 1.5)
        lento_set_loop(core, a, b, 1)
        lento_seek(core, a)
        lento_set_playing(core, 1)
        _ = Self.render(core, seconds: 2.6)
        #expect(lento_loop_passes(core) >= 4)
        let pos = lento_position(core)
        #expect(pos >= a && pos < b)
        #expect(lento_finished(core) == 0)
    }

    @Test func playingPastTheEndFinishes() throws {
        let core = try Self.makeCore(Self.sine(hz: 440, seconds: 1))
        defer { lento_destroy(core) }
        lento_set_speed(core, 2.0)
        lento_set_playing(core, 1)
        _ = Self.render(core, seconds: 1)
        #expect(lento_finished(core) == 1)
        #expect(lento_is_playing(core) == 0)
        #expect(lento_position(core) == lento_frames(core))
    }

    @Test func idleRenderIsSilent() throws {
        let core = try Self.makeCore(Self.sine(hz: 440, seconds: 1))
        defer { lento_destroy(core) }
        let out = Self.render(core, seconds: 0.1)
        #expect(out.allSatisfy { $0 == 0 })
    }

    @Test func rejectsBadArguments() {
        #expect(lento_create(0, 2) == nil)
        #expect(lento_create(44_100, 3) == nil)
        #expect(lento_load(nil, nil, 0) == -1)
    }

    @Test func exportStretchesLengthAndKeepsPitch() throws {
        let core = try Self.makeCore(Self.sine(hz: 440, seconds: 3))
        defer { lento_destroy(core) }
        final class Sink { var left: [Float] = [] }
        let sink = Sink()
        let ctx = Unmanaged.passUnretained(sink).toOpaque()
        let status = lento_export(core, 0, Int64(Self.rate * 2), 0.5, 0, { ctx, chunk, frames in
            let s = Unmanaged<Sink>.fromOpaque(ctx!).takeUnretainedValue()
            s.left += UnsafeBufferPointer(start: chunk![0]!, count: Int(frames))
            return 0
        }, ctx)
        #expect(status == 0)
        let seconds = Double(sink.left.count) / Self.rate
        #expect(abs(seconds - 4.0) < 0.05)
        #expect(abs(Self.frequency(sink.left) - 440) < 440 * 0.02)
    }

    @Test func exportCanBeCancelled() throws {
        let core = try Self.makeCore(Self.sine(hz: 440, seconds: 2))
        defer { lento_destroy(core) }
        let status = lento_export(core, 0, lento_frames(core), 0.5, 0, { _, _, _ in 1 }, nil)
        #expect(status == 1)
    }
}

func withPlanarPointers<R>(_ planes: [[Float]], _ body: (UnsafePointer<UnsafePointer<Float>?>) -> R) -> R {
    let ptrs = planes.map { plane -> UnsafeMutablePointer<Float> in
        let p = UnsafeMutablePointer<Float>.allocate(capacity: plane.count)
        p.initialize(from: plane, count: plane.count)
        return p
    }
    defer { ptrs.enumerated().forEach { $1.deallocate() } }
    let constPtrs: [UnsafePointer<Float>?] = ptrs.map { UnsafePointer($0) }
    return constPtrs.withUnsafeBufferPointer { body($0.baseAddress!) }
}

func withMutablePlanarPointers(_ planes: inout [[Float]], _ body: (UnsafePointer<UnsafeMutablePointer<Float>?>) -> Void) {
    let count = planes[0].count
    let ptrs = planes.map { _ in UnsafeMutablePointer<Float>.allocate(capacity: count) }
    defer { ptrs.forEach { $0.deallocate() } }
    let opt: [UnsafeMutablePointer<Float>?] = ptrs
    opt.withUnsafeBufferPointer { body($0.baseAddress!) }
    for i in planes.indices { planes[i] = Array(UnsafeBufferPointer(start: ptrs[i], count: count)) }
}
