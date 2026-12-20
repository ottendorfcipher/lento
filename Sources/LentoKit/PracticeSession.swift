import AVFoundation
import Foundation
import LentoCore
import Observation

/// The one open track: what the screen shows and every action it can take.
@MainActor
@Observable
public final class PracticeSession {
    public private(set) var title = ""
    public private(set) var fileURL: URL?
    public private(set) var sampleRate = 44_100.0
    public private(set) var frameCount: Int64 = 0
    public private(set) var peaks: [Float] = []
    public private(set) var position: Int64 = 0
    public private(set) var isPlaying = false
    public private(set) var isLoading = false
    public private(set) var settings = TrackSettings()
    public private(set) var exportProgress: Double?
    public var message: String?

    // Metronome (actions live in PracticeSession+Metronome.swift).
    public internal(set) var beats: BeatAnalysis?
    public internal(set) var isAnalyzing = false
    public internal(set) var pulse = BeatPulse()
    public internal(set) var countingIn = false
    var taps: [TapSample] = []
    var analysisTask: Task<Void, Never>?
    var analysisGeneration = 0
    var lastClickCount: Int64 = 0

    public var isLoaded: Bool { frameCount > 0 }

    let graph = PlaybackGraph()
    private let store: SettingsStore
    private var ticker: Timer?
    private var lastPasses: Int64 = 0
    private var saveTask: Task<Void, Never>?
    private var exportCancel = CancelFlag()

    public init(store: SettingsStore = SettingsStore()) {
        self.store = store
    }

    // MARK: Opening

    public func open(_ url: URL) async {
        guard exportProgress == nil else { message = "Wait for the export to finish first."; return }
        isLoading = true
        defer { isLoading = false }
        _ = await analysisTask?.value  // the beat finder reads the current track's samples
        do {
            let audio = try await Task.detached(priority: .userInitiated) { try AudioDecoder.decode(url) }.value
            let peaks = await Task.detached(priority: .userInitiated) { Waveform.peaks(of: audio.buffer) }.value
            try install(audio, peaks: peaks)
        } catch {
            message = error.localizedDescription
        }
    }

    private func install(_ audio: DecodedAudio, peaks: [Float]) throws {
        stopTicker()
        flushSave()
        try graph.load(audio)
        title = audio.title
        fileURL = audio.url
        sampleRate = audio.sampleRate
        frameCount = audio.frameCount
        self.peaks = peaks
        position = 0
        isPlaying = false
        lastPasses = 0
        resetMetronomeState()
        settings = store.load(for: audio.url)
        pushAll()
        pushMetronome()
        if settings.metronome.enabled { analyzeBeats() }
        startTicker()
    }

    // MARK: Transport

    public func togglePlay() { setPlaying(!isPlaying) }

    public func setPlaying(_ playing: Bool) {
        guard isLoaded else { return }
        do {
            try graph.setPlaying(playing)
            isPlaying = playing
        } catch {
            message = error.localizedDescription
        }
    }

    public func seek(to frame: Int64) {
        guard let core = graph.core else { return }
        let f = min(max(0, frame), frameCount)
        lento_seek(core, f)
        position = f
    }

    public func seek(bySeconds seconds: Double) {
        seek(to: position + Int64(seconds * sampleRate))
    }

    /// Back to A when a loop is on, otherwise to the start.
    public func returnToStart() {
        seek(to: settings.loopEnabled ? (settings.loopStart ?? 0) : 0)
    }

    // MARK: Speed and pitch

    public func setSpeed(_ speed: Double) { update { $0.speed = speed } }
    public func nudgeSpeed(byPercent delta: Int) {
        let percent = (settings.speed * 100).rounded() + Double(delta)
        setSpeed(percent / 100)
    }
    public func setSemitones(_ value: Int) { update { $0.semitones = value } }
    public func setCents(_ value: Int) { update { $0.cents = value } }
    public func resetPitch() { update { $0.semitones = 0; $0.cents = 0 } }
    public func setStepUp(_ stepUp: StepUp) { update { $0.stepUp = stepUp } }

    // MARK: Loop

    public func setLoopA(_ frame: Int64? = nil) { apply(settings.settingLoop(a: frame ?? position)) }
    public func setLoopB(_ frame: Int64? = nil) { apply(settings.settingLoop(b: frame ?? position)) }

    public func setLoop(from a: Int64, to b: Int64) {
        apply(settings.settingLoop(a: a, b: b).with { $0.loopEnabled = $0.hasLoop })
        if settings.loopEnabled { seek(to: settings.loopStart ?? 0) }
    }

    public func toggleLoop() {
        guard settings.hasLoop else { message = "Set A and B first ([ and ] keys)."; return }
        update { $0.loopEnabled.toggle() }
        if settings.loopEnabled, let a = settings.loopStart, let b = settings.loopEnd, position < a || position >= b {
            seek(to: a)
        }
    }

    public func clearLoop() { update { $0.loopStart = nil; $0.loopEnd = nil; $0.loopEnabled = false } }

    // MARK: Markers

    public func addMarker(named name: String? = nil) {
        let label = name ?? "Marker \(settings.markers.count + 1)"
        update { $0.markers.append(Marker(name: label, frame: position)) }
    }

    public func renameMarker(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update { s in s.markers = s.markers.map { $0.id == id ? $0.renamed(trimmed) : $0 } }
    }

    public func deleteMarker(_ id: UUID) { update { s in s.markers = s.markers.filter { $0.id != id } } }

    // MARK: Export

    /// Renders the loop (when on) or the whole track at the current speed and pitch.
    public func export(to destination: URL, loopOnly: Bool) async {
        guard let core = graph.core, exportProgress == nil else { return }
        let useLoop = loopOnly && settings.hasLoop
        let request = ExportRequest(start: useLoop ? settings.loopStart! : 0,
                                    end: useLoop ? settings.loopEnd! : frameCount,
                                    speed: settings.speed, semitones: settings.totalSemitones,
                                    destination: destination)
        let (rate, channels) = (graph.sampleRate, graph.channelCount)
        let cancel = CancelFlag()
        exportCancel = cancel
        exportProgress = 0
        defer { exportProgress = nil }
        let sendableCore = SendablePointer(core)
        do {
            try await Task.detached(priority: .userInitiated) { [weak self] in
                try Exporter.run(core: sendableCore.pointer, sampleRate: rate, channels: channels, request: request,
                                 progress: { p in Task { @MainActor in self?.exportProgress = p } },
                                 isCancelled: { cancel.isSet })
            }.value
            message = "Saved \(destination.lastPathComponent)."
        } catch is CancellationError {
            message = "Export cancelled."
        } catch {
            message = error.localizedDescription
        }
    }

    public func cancelExport() { exportCancel.set() }

    // MARK: Internals

    func update(_ change: (inout TrackSettings) -> Void) { apply(settings.with(change)) }

    private func apply(_ next: TrackSettings) {
        guard next != settings else { return }
        let metronomeChanged = next.metronome != settings.metronome
        settings = next
        pushAll()
        if metronomeChanged { pushMetronome() }
        scheduleSave()
    }

    private func pushAll() {
        guard let core = graph.core else { return }
        lento_set_speed(core, settings.speed)
        lento_set_pitch(core, settings.totalSemitones)
        lento_set_loop(core, settings.loopStart ?? 0, settings.loopEnd ?? 0, settings.loopEnabled ? 1 : 0)
    }

    private func startTicker() {
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    func tick() {
        guard let core = graph.core else { return }
        position = lento_position(core)
        let playing = lento_is_playing(core) != 0
        if isPlaying, !playing {
            graph.pauseEngineIfIdle()
            isPlaying = false
        }
        let passes = lento_loop_passes(core)
        if passes != lastPasses {
            lastPasses = passes
            let next = settings.stepUp.nextSpeed(after: settings.speed)
            if next != settings.speed { setSpeed(next) }
        }
        tickMetronome(core)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
    }

    private func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        guard let url = fileURL else { return }
        do { try store.save(settings, for: url) } catch {
            message = "Couldn't save markers: \(error.localizedDescription)"
        }
    }

    public func saveNow() { flushSave() }
}

/// Thread-safe one-way switch the export task polls between chunks.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Lets the core pointer cross into the export task; the session keeps the core alive meanwhile.
struct SendablePointer: @unchecked Sendable {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
}
