import Foundation

enum PartKind: String, CaseIterable, Codable, Identifiable {
    case intro, verse, preChorus, chorus, bridge, outro
    /// A 4-bar loop that plays underneath the whole song (usually bass and drums).
    case backing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .intro: "Intro"
        case .verse: "Verse"
        case .preChorus: "Pre-chorus"
        case .chorus: "Chorus"
        case .bridge: "Bridge"
        case .outro: "Outro"
        case .backing: "Throughout"
        }
    }

    var short: String {
        switch self {
        case .intro: "Intro"
        case .verse: "V"
        case .preChorus: "PC"
        case .chorus: "C"
        case .bridge: "Bridge"
        case .outro: "Outro"
        case .backing: "Thru"
        }
    }
}

struct RecordedNote: Codable, Equatable {
    var note: UInt8
    var velocity: UInt8
    /// Beats from the start of the part.
    var start: Double
    var duration: Double

    init(note: UInt8, velocity: UInt8, start: Double, duration: Double) {
        self.note = note
        self.velocity = velocity
        self.start = start
        self.duration = duration
    }

    /// Written compactly as `[pitch, velocity, startBeat, durationBeats]`; the older object form still loads.
    init(from decoder: Decoder) throws {
        if var list = try? decoder.unkeyedContainer() {
            note = try list.decode(UInt8.self)
            velocity = try list.decode(UInt8.self)
            start = try list.decode(Double.self)
            duration = try list.decode(Double.self)
            return
        }
        let c = try decoder.container(keyedBy: LegacyKeys.self)
        note = try c.decode(UInt8.self, forKey: .note)
        velocity = try c.decode(UInt8.self, forKey: .velocity)
        start = try c.decode(Double.self, forKey: .start)
        duration = try c.decode(Double.self, forKey: .duration)
    }

    func encode(to encoder: Encoder) throws {
        var list = encoder.unkeyedContainer()
        try list.encode(note)
        try list.encode(velocity)
        try list.encode(start)
        try list.encode(duration)
    }

    private enum LegacyKeys: String, CodingKey { case note, velocity, start, duration }
}

struct Track: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// General MIDI program (ignored for drum tracks).
    var program: Int
    var isDrums: Bool
    var muted = false
    /// Playback level (1 = as recorded). Scales note velocity.
    var volume = 1.0
    var notes: [RecordedNote]

    enum CodingKeys: String, CodingKey { case id, name, program, isDrums, muted, volume, notes }

    init(id: UUID = UUID(), name: String, program: Int, isDrums: Bool, muted: Bool = false,
         volume: Double = 1, notes: [RecordedNote]) {
        self.id = id
        self.name = name
        self.program = program
        self.isDrums = isDrums
        self.muted = muted
        self.volume = volume
        self.notes = notes
    }

    /// Songs saved before track volumes existed have no `volume`, so it is optional when reading.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        program = try c.decode(Int.self, forKey: .program)
        isDrums = try c.decode(Bool.self, forKey: .isDrums)
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        notes = try c.decode([RecordedNote].self, forKey: .notes)
    }
}

struct Song: Codable {
    static let beatsPerBar = 4.0
    static let barsPerPart = 4.0
    static let beatsPerPart = beatsPerBar * barsPerPart

    var bpm = 100.0
    var preChorus = false
    var click = true
    /// Grid in beats applied to recorded note starts; 0 = off.
    var quantize = 0.25
    var tracks: [String: [Track]] = [:]
    func tracks(_ part: PartKind) -> [Track] { tracks[part.rawValue] ?? [] }

    /// Intro, C, V, C, V, C, Bridge, C, Outro — with an optional pre-chorus after each verse.
    var arrangement: [PartKind] {
        let verse: [PartKind] = preChorus ? [.verse, .preChorus] : [.verse]
        return [.intro, .chorus] + verse + [.chorus] + verse + [.chorus, .bridge, .chorus, .outro]
    }
}
