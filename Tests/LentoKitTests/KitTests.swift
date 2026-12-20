import AVFoundation
import Foundation
import Testing
@testable import LentoKit
import LentoCore

func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lento-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Writes a stereo 440 Hz test tone as a WAV file.
func writeTone(to url: URL, seconds: Double, rate: Double = 44_100, channels: AVAudioChannelCount = 2) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
    let frames = AVAudioFrameCount(rate * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    for ch in 0..<Int(channels) {
        for i in 0..<Int(frames) { buffer.floatChannelData![ch][i] = Float(0.4 * sin(2 * .pi * 440 * Double(i) / rate)) }
    }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                   AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    try file.write(from: buffer)
}

struct SettingsTests {
    @Test func clampsOutOfRangeValues() {
        let s = TrackSettings().with { $0.speed = 9; $0.semitones = -40; $0.cents = 80 }
        #expect(s.speed == 1.5)
        #expect(s.semitones == -12)
        #expect(s.cents == 50)
    }

    @Test func updatesReturnCopies() {
        let original = TrackSettings()
        let changed = original.with { $0.speed = 0.6 }
        #expect(original.speed == 1.0)
        #expect(changed.speed == 0.6)
    }

    @Test func totalSemitonesCombinesCents() {
        #expect(TrackSettings().with { $0.semitones = -1; $0.cents = 20 }.totalSemitones == -0.8)
    }

    @Test func loopPointsSwapWhenReversed() {
        let s = TrackSettings().settingLoop(a: 500).settingLoop(b: 100)
        #expect(s.loopStart == 100)
        #expect(s.loopEnd == 500)
        #expect(s.hasLoop)
    }

    @Test func emptyLoopCannotStayEnabled() {
        let s = TrackSettings().with { $0.loopEnabled = true }.settingLoop(a: 50, b: 50)
        #expect(!s.hasLoop)
        #expect(!s.loopEnabled)
    }

    @Test func markersStaySorted() {
        let s = TrackSettings().with {
            $0.markers = [Marker(name: "C", frame: 300), Marker(name: "A", frame: 10)]
        }
        #expect(s.markers.map(\.name) == ["A", "C"])
        #expect(s.markers[0].renamed("Intro").name == "Intro")
    }

    @Test func stepUpRisesToTargetThenStops() {
        var step = StepUp()
        #expect(step.nextSpeed(after: 0.6) == 0.6)  // disabled
        step.enabled = true
        step.stepPercent = 10
        step.targetPercent = 75
        #expect(abs(step.nextSpeed(after: 0.6) - 0.7) < 1e-9)
        #expect(step.nextSpeed(after: 0.7) == 0.75)
        #expect(step.nextSpeed(after: 0.75) == 0.75)
    }
}

struct StoreTests {
    @Test func roundTripsSettings() throws {
        let store = SettingsStore(directory: try tempDir())
        let track = URL(fileURLWithPath: "/music/elgar.m4a")
        let saved = TrackSettings().with { $0.speed = 0.7; $0.markers = [Marker(name: "Fig 3", frame: 1234)] }
        try store.save(saved, for: track)
        #expect(store.load(for: track) == saved)
        #expect(store.load(for: URL(fileURLWithPath: "/music/other.m4a")) == TrackSettings())
    }

    @Test func brokenFileGivesDefaults() throws {
        let store = SettingsStore(directory: try tempDir())
        let track = URL(fileURLWithPath: "/music/broken.mp3")
        try Data("not json".utf8).write(to: store.file(for: track))
        #expect(store.load(for: track) == TrackSettings())
    }
}

struct FormatTests {
    @Test func clockFormatsMinutesSecondsTenths() {
        #expect(TimeFormat.clock(frames: Int64(83.45 * 44_100), sampleRate: 44_100) == "1:23.4")
        #expect(TimeFormat.clock(frames: 0, sampleRate: 48_000) == "0:00.0")
        #expect(TimeFormat.clock(frames: -5, sampleRate: 0) == "0:00.0")
    }

    @Test func concertAReflectsCents() {
        #expect(TimeFormat.concertA(semitones: 0) == "A = 440.0 Hz")
        #expect(TimeFormat.concertA(semitones: 0.12) == "A = 443.1 Hz")
    }

    @Test func peaksAreNormalisedAndBucketed() {
        let data: [Float] = [0, 0.5, 0.25, 0.1, 0.2, 0.05]
        let p = Waveform.peaks(frames: data.count, buckets: 3) { start, count in
            data[start..<start + count].max() ?? 0
        }
        #expect(p == [1, 0.5, 0.4])
        #expect(Waveform.peaks(frames: 0, buckets: 10) { _, _ in 1 } == [])
    }

    @Test func exportFormatFollowsExtension() {
        #expect(ExportFormat(url: URL(fileURLWithPath: "/x/a.WAV")) == .wav)
        #expect(ExportFormat(url: URL(fileURLWithPath: "/x/a.m4a")) == .m4a)
    }
}

struct FileTests {
    @Test func decodesAndPeaks() throws {
        let url = try tempDir().appendingPathComponent("tone.wav")
        try writeTone(to: url, seconds: 1.5)
        let audio = try AudioDecoder.decode(url)
        #expect(audio.channelCount == 2)
        #expect(audio.frameCount == 66_150)
        #expect(audio.title == "tone")
        let peaks = Waveform.peaks(of: audio.buffer, buckets: 100)
        #expect(peaks.count == 100)
        #expect(peaks.max() == 1)
    }

    @Test func unreadableFileThrowsFriendlyError() throws {
        let url = try tempDir().appendingPathComponent("junk.mp3")
        try Data("nope".utf8).write(to: url)
        #expect(throws: LentoError.self) { try AudioDecoder.decode(url) }
    }

    @Test func exportsSlowedWavFile() throws {
        let dir = try tempDir()
        let src = dir.appendingPathComponent("tone.wav")
        try writeTone(to: src, seconds: 2)
        let audio = try AudioDecoder.decode(src)
        let graph = PlaybackGraph()
        try graph.load(audio)
        let core = try #require(graph.core)
        let out = dir.appendingPathComponent("slow.wav")
        var lastProgress = 0.0
        try Exporter.run(core: core, sampleRate: 44_100, channels: 2,
                         request: ExportRequest(start: 0, end: 44_100, speed: 0.5, semitones: 0, destination: out),
                         progress: { lastProgress = $0 }, isCancelled: { false })
        let result = try AudioDecoder.decode(out)
        #expect(abs(Double(result.frameCount) - 88_200) < 2_000)
        #expect(lastProgress > 0.95)
    }
}

@MainActor
struct SessionTests {
    func openTone(seconds: Double = 3) async throws -> PracticeSession {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("etude.wav")
        try writeTone(to: url, seconds: seconds)
        let session = PracticeSession(store: SettingsStore(directory: dir.appendingPathComponent("store")))
        await session.open(url)
        #expect(session.message == nil)
        return session
    }

    @Test func openingLoadsTrack() async throws {
        let s = try await openTone()
        #expect(s.isLoaded)
        #expect(s.title == "etude")
        #expect(s.frameCount == 132_300)
        #expect(!s.peaks.isEmpty)
    }

    @Test func loopAndMarkersPersistAcrossReopen() async throws {
        let s = try await openTone()
        s.seek(to: 44_100)
        s.setLoopA()
        s.addMarker(named: "Letter A")
        s.setLoopB(88_200)
        s.toggleLoop()
        s.setSpeed(0.65)
        s.setCents(12)
        #expect(s.settings.loopEnabled)
        s.saveNow()
        let url = try #require(s.fileURL)
        await s.open(url)
        #expect(s.settings.loopStart == 44_100)
        #expect(s.settings.loopEnd == 88_200)
        #expect(s.settings.markers.map(\.name) == ["Letter A"])
        #expect(s.settings.speed == 0.65)
        #expect(s.settings.cents == 12)
    }

    @Test func toggleLoopWithoutPointsExplains() async throws {
        let s = try await openTone()
        s.toggleLoop()
        #expect(!s.settings.loopEnabled)
        #expect(s.message != nil)
    }

    @Test func nudgesAndMarkerEdits() async throws {
        let s = try await openTone()
        s.nudgeSpeed(byPercent: -5)
        #expect(abs(s.settings.speed - 0.95) < 1e-9)
        s.addMarker()
        let id = try #require(s.settings.markers.first?.id)
        s.renameMarker(id, to: "  Coda ")
        #expect(s.settings.markers.first?.name == "Coda")
        s.renameMarker(id, to: "   ")
        #expect(s.settings.markers.first?.name == "Coda")
        s.deleteMarker(id)
        #expect(s.settings.markers.isEmpty)
        s.seek(bySeconds: -10)
        #expect(s.position == 0)
    }

    @Test func badFileShowsMessage() async throws {
        let url = try tempDir().appendingPathComponent("bad.mp3")
        try Data("x".utf8).write(to: url)
        let s = PracticeSession(store: SettingsStore(directory: try tempDir()))
        await s.open(url)
        #expect(!s.isLoaded)
        #expect(s.message != nil)
    }
}
