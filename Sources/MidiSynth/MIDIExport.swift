import Foundation

/// Writes the whole song, laid out in arrangement order, as a Standard MIDI File (format 1).
///
/// - Track 1 holds tempo, time signature and a marker at the start of every section.
/// - Every recorded track becomes its own MIDI track, named "Part: Track", with its notes at each point
///   the part plays. Throughout tracks run for the whole song.
/// - Muted tracks are left out; track volume is applied to note velocity, as in playback.
/// - Drums use channel 10; instruments get their own channel with a program change.
enum MIDIFileExport {
    static let ticksPerBeat = 480

    private struct Event {
        var tick: Int
        var isOn: Bool
        var note: UInt8
        var velocity: UInt8
    }

    private struct OutTrack {
        var name: String
        var channel: UInt8
        var program: Int?
        var events: [Event]
    }

    static func data(for song: Song) -> Data {
        let sections = song.arrangement
        let beatsPerPart = Song.beatsPerPart
        func tick(_ beat: Double) -> Int { Int((beat * Double(ticksPerBeat)).rounded()) }

        // One channel per instrument, skipping channel 10 (index 9), which is for drums.
        var channelForProgram: [Int: UInt8] = [:]
        func assignChannel(_ program: Int) -> UInt8 {
            if let known = channelForProgram[program] { return known }
            let slot = UInt8(channelForProgram.count % 15)
            let channel = slot >= 9 ? slot + 1 : slot
            channelForProgram[program] = channel
            return channel
        }

        var tracks: [OutTrack] = []
        func add(_ part: PartKind, playingAt sectionIndexes: [Int]) {
            for track in song.tracks(part) where !track.muted && track.volume > 0.001 {
                var events: [Event] = []
                for index in sectionIndexes {
                    let base = Double(index) * beatsPerPart
                    for n in track.notes {
                        let on = tick(base + n.start)
                        let off = max(on + 1, tick(base + n.start + n.duration))
                        let velocity = UInt8(min(127, max(1, (Double(n.velocity) * track.volume).rounded())))
                        events.append(Event(tick: on, isOn: true, note: n.note, velocity: velocity))
                        events.append(Event(tick: off, isOn: false, note: n.note, velocity: 0))
                    }
                }
                guard !events.isEmpty else { continue }
                tracks.append(OutTrack(
                    name: "\(part.title): \(track.name)",
                    channel: track.isDrums ? 9 : assignChannel(track.program),
                    program: track.isDrums ? nil : track.program,
                    events: events))
            }
        }
        for part in PartKind.allCases where part != .backing {
            let at = sections.indices.filter { sections[$0] == part }
            if !at.isEmpty { add(part, playingAt: at) }
        }
        add(.backing, playingAt: Array(sections.indices))

        let endTick = tick(Double(sections.count) * beatsPerPart)

        var body: [[UInt8]] = [conductorTrack(song: song, sections: sections, endTick: endTick, tick: tick)]
        body += tracks.map(encode)

        var file = Array("MThd".utf8) + be32(6) + be16(1) + be16(body.count) + be16(ticksPerBeat)
        for track in body { file += Array("MTrk".utf8) + be32(track.count) + track }
        return Data(file)
    }

    // MARK: - Encoding

    private static func conductorTrack(
        song: Song, sections: [PartKind], endTick: Int, tick: (Double) -> Int
    ) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes += meta(0, 0x03, Array("MidiSynth song".utf8))
        let microseconds = Int(60_000_000 / song.bpm)
        bytes += meta(0, 0x51, [UInt8(microseconds >> 16 & 0xFF), UInt8(microseconds >> 8 & 0xFF), UInt8(microseconds & 0xFF)])
        bytes += meta(0, 0x58, [4, 2, 24, 8])  // 4/4
        var last = 0
        for (i, part) in sections.enumerated() {
            let at = tick(Double(i) * Song.beatsPerPart)
            bytes += meta(at - last, 0x06, Array(part.title.utf8))  // marker
            last = at
        }
        bytes += meta(endTick - last, 0x2F, [])
        return bytes
    }

    private static func encode(_ track: OutTrack) -> [UInt8] {
        var bytes = meta(0, 0x03, Array(track.name.utf8))
        if let program = track.program {
            bytes += [0x00, 0xC0 | track.channel, UInt8(min(max(program, 0), 127))]
        }
        // Note-offs sort before note-ons at the same tick so repeated notes retrigger cleanly.
        let events = track.events.sorted { $0.tick != $1.tick ? $0.tick < $1.tick : (!$0.isOn && $1.isOn) }
        var last = 0
        for event in events {
            bytes += vlq(event.tick - last)
            bytes += [(event.isOn ? 0x90 : 0x80) | track.channel, event.note, event.velocity]
            last = event.tick
        }
        bytes += meta(0, 0x2F, [])
        return bytes
    }

    private static func vlq(_ value: Int) -> [UInt8] {
        var v = value
        var bytes = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        return bytes.reversed()
    }

    private static func meta(_ delta: Int, _ type: UInt8, _ payload: [UInt8]) -> [UInt8] {
        vlq(delta) + [0xFF, type] + vlq(payload.count) + payload
    }

    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v & 0xFFFF) }
}
