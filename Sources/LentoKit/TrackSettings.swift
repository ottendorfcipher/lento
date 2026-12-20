import CryptoKit
import Foundation

public struct Marker: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let frame: Int64

    public init(id: UUID = UUID(), name: String, frame: Int64) {
        self.id = id
        self.name = name
        self.frame = frame
    }

    public func renamed(_ newName: String) -> Marker { Marker(id: id, name: newName, frame: frame) }
}

/// Speeds the loop up after each pass until it reaches the target (e.g. 60% -> 100% in 5% steps).
public struct StepUp: Codable, Equatable, Sendable {
    public var enabled = false
    public var stepPercent = 5
    public var targetPercent = 100
    public init() {}

    public func nextSpeed(after current: Double) -> Double {
        guard enabled else { return current }
        let target = Double(targetPercent) / 100
        guard current < target else { return current }
        return min(target, current + Double(stepPercent) / 100)
    }
}

/// Everything remembered per track. Updated by returning copies, never in place.
public struct TrackSettings: Codable, Equatable, Sendable {
    public static let speedRange = 0.25...1.5
    public static let semitoneRange = -12...12
    public static let centRange = -50...50

    public var speed = 1.0
    public var semitones = 0
    public var cents = 0
    public var loopStart: Int64?
    public var loopEnd: Int64?
    public var loopEnabled = false
    public var markers: [Marker] = []
    public var stepUp = StepUp()
    public var metronome = MetronomeSettings()

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case speed, semitones, cents, loopStart, loopEnd, loopEnabled, markers, stepUp, metronome
    }

    /// Missing keys take their defaults, so files saved by older versions keep their settings.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TrackSettings()
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? d.speed
        semitones = try c.decodeIfPresent(Int.self, forKey: .semitones) ?? d.semitones
        cents = try c.decodeIfPresent(Int.self, forKey: .cents) ?? d.cents
        loopStart = try c.decodeIfPresent(Int64.self, forKey: .loopStart)
        loopEnd = try c.decodeIfPresent(Int64.self, forKey: .loopEnd)
        loopEnabled = try c.decodeIfPresent(Bool.self, forKey: .loopEnabled) ?? d.loopEnabled
        markers = try c.decodeIfPresent([Marker].self, forKey: .markers) ?? d.markers
        stepUp = try c.decodeIfPresent(StepUp.self, forKey: .stepUp) ?? d.stepUp
        metronome = try c.decodeIfPresent(MetronomeSettings.self, forKey: .metronome) ?? d.metronome
    }

    /// Combined shift handed to the engine, e.g. -1 st and +20 cents -> -0.8.
    public var totalSemitones: Double { Double(semitones) + Double(cents) / 100 }
    public var hasLoop: Bool { (loopStart ?? 0) < (loopEnd ?? 0) && loopStart != nil && loopEnd != nil }

    public func with(_ change: (inout TrackSettings) -> Void) -> TrackSettings {
        var copy = self
        change(&copy)
        copy.speed = min(max(copy.speed, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        copy.semitones = min(max(copy.semitones, Self.semitoneRange.lowerBound), Self.semitoneRange.upperBound)
        copy.cents = min(max(copy.cents, Self.centRange.lowerBound), Self.centRange.upperBound)
        copy.markers.sort { $0.frame < $1.frame }
        copy.metronome = copy.metronome.clamped()
        return copy
    }

    /// Sets A or B, swapping them if A would land after B.
    public func settingLoop(a: Int64? = nil, b: Int64? = nil) -> TrackSettings {
        with { s in
            if let a { s.loopStart = a }
            if let b { s.loopEnd = b }
            if let start = s.loopStart, let end = s.loopEnd, start > end {
                s.loopStart = end
                s.loopEnd = start
            }
            if !s.hasLoop { s.loopEnabled = false }
        }
    }
}

/// Saves settings as small JSON files, one per track, keyed by a hash of the file's path.
public struct SettingsStore: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lento/tracks", isDirectory: true)
    }

    func file(for track: URL) -> URL {
        let digest = SHA256.hash(data: Data(track.standardizedFileURL.path.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(name).json")
    }

    /// Missing or unreadable files give default settings; a broken file is never fatal.
    public func load(for track: URL) -> TrackSettings {
        guard let data = try? Data(contentsOf: file(for: track)),
              let settings = try? JSONDecoder().decode(TrackSettings.self, from: data) else {
            return TrackSettings()
        }
        return settings.with { _ in }
    }

    public func save(_ settings: TrackSettings, for track: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: file(for: track), options: .atomic)
    }
}
