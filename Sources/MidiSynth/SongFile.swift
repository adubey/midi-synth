import Foundation

/// The editable project file: pretty-printed JSON that keeps parts, tracks, volumes, mutes and tempo.
///
///     "song" → "tracks" → "<part>" → [ { "name", "program", "isDrums", "muted", "volume",
///                                        "notes": [ [pitch, velocity, startBeat, durationBeats], … ] } ]
///
/// Beats count from the start of the 4-bar part (16 beats). Edit it in any text editor and open it again.
enum SongFile {
    static let format = "midisynth-song"

    private struct Output: Encodable {
        var format = SongFile.format
        var version = 1
        var notes = "[pitch, velocity, startBeat, durationBeats]; parts are 16 beats (4 bars of 4/4)"
        var song: Song
    }

    private struct Input: Decodable {
        var song: Song
    }

    static func encode(_ song: Song) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var text = String(decoding: try encoder.encode(Output(song: song)), as: UTF8.self)
        // Keep each note on one line.
        let number = #"(-?[0-9.eE+\-]+)"#
        text = text.replacingOccurrences(
            of: #"\[\s*"# + number + #",\s*"# + number + #",\s*"# + number + #",\s*"# + number + #"\s*\]"#,
            with: "[$1, $2, $3, $4]", options: .regularExpression)
        return Data(text.utf8)
    }

    static func decode(_ data: Data) throws -> Song {
        if let file = try? JSONDecoder().decode(Input.self, from: data) { return file.song }
        return try JSONDecoder().decode(Song.self, from: data)  // a bare song, e.g. the autosave
    }
}
