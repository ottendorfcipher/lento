import Foundation

/// Metronome choices, saved per track. Every field decodes with a default, so settings files
/// written before a field existed still load.
public struct MetronomeSettings: Codable, Equatable, Sendable {
    public static let beatsPerBarRange = 1...12
    public static let nudgeRange = -500...500
    public static let subdivisions = [1, 2, 3, 4]
    public static let bpmRange = 20.0...320.0

    public var enabled = false
    public var sound = true
    public var volume = 0.7
    public var flash = true
    public var clickOnly = false
    public var countIn = false
    public var beatsPerBar = 4
    /// Moves beat 1 by this many beats from where Lento guessed it.
    public var downbeatShift = 0
    /// 1 = off; 2, 3 or 4 clicks per beat.
    public var subdivision = 1
    /// Shifts every click by this many milliseconds of track time; positive = later.
    public var nudgeMs = 0
    /// nil = find the tempo automatically; otherwise search close to this BPM.
    public var tempoHint: Double?

    public init() {}

    public func clamped() -> MetronomeSettings {
        var c = self
        c.volume = min(max(c.volume, 0), 1)
        c.beatsPerBar = min(max(c.beatsPerBar, Self.beatsPerBarRange.lowerBound), Self.beatsPerBarRange.upperBound)
        c.subdivision = Self.subdivisions.contains(c.subdivision) ? c.subdivision : 1
        c.nudgeMs = min(max(c.nudgeMs, Self.nudgeRange.lowerBound), Self.nudgeRange.upperBound)
        if let hint = c.tempoHint {
            c.tempoHint = hint.isFinite ? min(max(hint, Self.bpmRange.lowerBound), Self.bpmRange.upperBound) : nil
        }
        return c
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, sound, volume, flash, clickOnly, countIn, beatsPerBar, downbeatShift, subdivision, nudgeMs, tempoHint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MetronomeSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? d.sound
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? d.volume
        flash = try c.decodeIfPresent(Bool.self, forKey: .flash) ?? d.flash
        clickOnly = try c.decodeIfPresent(Bool.self, forKey: .clickOnly) ?? d.clickOnly
        countIn = try c.decodeIfPresent(Bool.self, forKey: .countIn) ?? d.countIn
        beatsPerBar = try c.decodeIfPresent(Int.self, forKey: .beatsPerBar) ?? d.beatsPerBar
        downbeatShift = try c.decodeIfPresent(Int.self, forKey: .downbeatShift) ?? d.downbeatShift
        subdivision = try c.decodeIfPresent(Int.self, forKey: .subdivision) ?? d.subdivision
        nudgeMs = try c.decodeIfPresent(Int.self, forKey: .nudgeMs) ?? d.nudgeMs
        tempoHint = try c.decodeIfPresent(Double.self, forKey: .tempoHint)
    }
}
