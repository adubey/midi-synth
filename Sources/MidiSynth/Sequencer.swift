import Foundation

func debugLog(_ message: @autoclosure () -> String) {
    if ProcessInfo.processInfo.environment["MIDISYNTH_LOG"] == "1" {
        FileHandle.standardError.write(Data((message() + "\n").utf8))
    }
}

struct SequencerStatus: Equatable {
    enum State { case stopped, countIn, playing, recording }
    var state = State.stopped
    var isSong = false
    var part: PartKind?
    /// Beats since the start of the timeline; negative during the count-in.
    var beat = 0.0
}

/// Plays and records tracks against a steady clock. Owns the `Song`; the UI works on a mirror of it.
///
/// A 2 ms timer on a real-time-priority queue fires every note whose time has arrived. All shared state
/// is guarded by `lock`; notes are sent to the audio engine after the lock is released.
final class Sequencer {
    private struct Action {
        var beat: Double
        var on: Bool
        var program: Int  // -1 = drums
        var note: UInt8
        var velocity: UInt8
    }

    private struct Held {
        var note: UInt8
        var start: Double
        var velocity: UInt8
        var program: Int
        var isDrums: Bool
    }

    private struct Raw {
        var note: UInt8
        var velocity: UInt8
        var start: Double
        var duration: Double
        var program: Int
        var isDrums: Bool
    }

    private enum Plan {
        case loop(PartKind)
        case song([PartKind])
    }

    var onStatus: ((SequencerStatus) -> Void)?
    var onSong: ((Song) -> Void)?

    private let engine: SynthEngine
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "MidiSynth.sequencer", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    // Guarded by `lock`.
    private var song: Song
    private var plan: Plan?
    private var origin: Int64 = 0  // uptime nanoseconds at beat 0
    private var lastBeat = 0.0
    private var recordingPart: PartKind?
    private var held: [Int: Held] = [:]
    private var raw: [Raw] = []
    private var pendingOffs: [Action] = []
    private var lastPosted = SequencerStatus()
    private var maxLateMs = 0.0
    private var firedNotes = 0

    private static var fileURL: URL {
        if let path = ProcessInfo.processInfo.environment["MIDISYNTH_SONG_FILE"] { return URL(fileURLWithPath: path) }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MidiSynth", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("song.json")
    }

    init(engine: SynthEngine) {
        self.engine = engine
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode(Song.self, from: data) {
            song = saved
        } else {
            song = Song()
        }
    }

    private func now() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds) }

    /// Current timeline position. Caller holds the lock.
    private func beatNow() -> Double {
        Double(now() - origin) / 1e9 * song.bpm / 60
    }

    private func save(_ song: Song) {
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(song) { try? data.write(to: Self.fileURL, options: .atomic) }
        }
    }

    // MARK: - Song editing

    func snapshot() -> Song {
        lock.lock(); defer { lock.unlock() }
        return song
    }

    func edit(_ change: (inout Song) -> Void) {
        lock.lock()
        change(&song)
        let copy = song
        lock.unlock()
        save(copy)
        DispatchQueue.main.async { [weak self] in self?.onSong?(copy) }
    }

    /// Replaces the whole song (opening a project file).
    func load(_ newSong: Song) {
        stop()
        edit { $0 = newSong }
    }

    /// Slider drags: update the level immediately without writing to disk each time. Call `saveNow()` afterwards.
    func setTrackVolume(_ part: PartKind, _ id: UUID, _ volume: Double) {
        lock.lock()
        if let i = song.tracks[part.rawValue]?.firstIndex(where: { $0.id == id }) {
            song.tracks[part.rawValue]![i].volume = volume
        }
        lock.unlock()
    }

    func saveNow() { save(snapshot()) }

    /// Changes tempo without jumping the playhead.
    func setBPM(_ bpm: Double) {
        lock.lock()
        if plan != nil {
            let beat = beatNow()
            origin = now() - Int64(beat * 60 / bpm * 1e9)
        }
        song.bpm = bpm
        let copy = song
        lock.unlock()
        save(copy)
        DispatchQueue.main.async { [weak self] in self?.onSong?(copy) }
    }

    // MARK: - Transport

    func playPart(_ part: PartKind) { start(.loop(part), record: nil) }
    func playSong() { start(.song(snapshot().arrangement), record: nil) }
    func record(_ part: PartKind) { start(.loop(part), record: part) }

    func stop(fromTick: Bool = false) {
        lock.lock()
        timer?.cancel()
        timer = nil
        plan = nil
        recordingPart = nil
        held = [:]
        raw = []
        pendingOffs = []
        let fired = firedNotes
        let late = maxLateMs
        maxLateMs = 0
        lastPosted = SequencerStatus()
        lock.unlock()
        if !fromTick { queue.sync {} }  // wait out a tick that is already running
        engine.stopPlayback()
        debugLog("Sequencer stopped (\(fired) notes played, worst scheduling lag \(String(format: "%.1f", late)) ms)")
        DispatchQueue.main.async { [weak self] in self?.onStatus?(SequencerStatus()) }
    }

    private func start(_ newPlan: Plan, record: PartKind?) {
        stop()

        // Load every instrument before the clock starts so no note is late.
        lock.lock()
        var programs = Set(song.tracks.values.flatMap { $0 }.map { $0.isDrums ? -1 : $0.program })
        lock.unlock()
        programs.insert(-1)  // click
        if record != nil { programs.insert(engine.liveProgram) }
        for program in programs { engine.prepare(program: program) }

        lock.lock()
        plan = newPlan
        recordingPart = record
        firedNotes = 0
        raw = []
        held = [:]
        pendingOffs = []
        let countIn = record == nil ? 0 : Song.beatsPerBar
        origin = now() + Int64(countIn * 60 / song.bpm * 1e9)
        lastBeat = -countIn - 0.0001
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        lock.unlock()
        t.resume()
    }

    // MARK: - Recording input

    /// Called from the MIDI thread or the main thread for every note the player plays.
    func noteEvent(_ event: MIDIEvent) {
        lock.lock()
        defer { lock.unlock() }
        guard recordingPart != nil else { return }
        let beat = beatNow()
        guard beat >= -0.2, beat < Song.beatsPerPart else { return }

        switch event {
        case let .noteOn(channel, note, velocity):
            let drums = channel == 9
            held[Int(note) + (drums ? 1000 : 0)] = Held(
                note: note, start: max(beat, 0), velocity: velocity,
                program: drums ? -1 : engine.liveProgram, isDrums: drums)
        case let .noteOff(channel, note):
            let drums = channel == 9
            if let h = held.removeValue(forKey: Int(note) + (drums ? 1000 : 0)) {
                raw.append(Raw(
                    note: h.note, velocity: h.velocity, start: h.start,
                    duration: max(beat - h.start, 0.05), program: h.program, isDrums: h.isDrums))
            }
        default:
            break
        }
    }

    /// Turns the captured notes into tracks and adds them to the song. Caller holds the lock.
    private func commitRecording() -> Song? {
        guard let part = recordingPart else { return nil }
        recordingPart = nil
        let bpp = Song.beatsPerPart

        for h in held.values {
            raw.append(Raw(
                note: h.note, velocity: h.velocity, start: h.start, duration: bpp - h.start,
                program: h.program, isDrums: h.isDrums))
        }
        held = [:]

        let grid = song.quantize
        var groups: [Int: [RecordedNote]] = [:]
        for r in raw {
            var start = grid > 0 ? (r.start / grid).rounded() * grid : r.start
            if start >= bpp { start = 0 }  // played just before the loop restarts
            let duration = max(0.05, min(r.duration, bpp - start))
            groups[r.program, default: []].append(
                RecordedNote(note: r.note, velocity: r.velocity, start: start, duration: duration))
        }
        raw = []
        guard !groups.isEmpty else { return nil }

        for program in groups.keys.sorted() {
            let isDrums = program < 0
            let base = isDrums ? "Drums" : GMInstruments.names[min(max(program, 0), 127)]
            let sameName = song.tracks(part).filter { $0.name.hasPrefix(base) }.count
            let notes = groups[program]!.sorted { $0.start < $1.start }
            song.tracks[part.rawValue, default: []].append(
                Track(name: "\(base) \(sameName + 1)", program: max(program, 0), isDrums: isDrums, notes: notes))
            debugLog("Recorded \(part.title): \(base) \(sameName + 1), \(notes.count) notes")
        }
        return song
    }

    // MARK: - Clock

    private func tick() {
        var actions: [Action] = []
        var clicks: [Bool] = []
        var committed: Song?
        var ended = false
        var status = SequencerStatus()
        var post = false

        lock.lock()
        guard let plan else {
            lock.unlock()
            return
        }
        let a = lastBeat
        let b = beatNow()
        lastBeat = b
        let bpp = Song.beatsPerPart

        if recordingPart != nil, b >= bpp { committed = commitRecording() }

        if song.click, recordingPart != nil, floor(b) >= floor(a) + 1 {
            for n in (Int(floor(a)) + 1)...Int(floor(b)) where Double(n) < bpp { clicks.append(n % 4 == 0) }
        }

        func emit(_ part: PartKind, base: Double) {
            for track in song.tracks(part) where !track.muted && track.volume > 0.001 {
                let volume = track.volume
                let program = track.isDrums ? -1 : track.program
                for n in track.notes {
                    let start = base + n.start
                    guard start > a, start <= b else { continue }
                    let velocity = UInt8(min(127, max(1, (Double(n.velocity) * volume).rounded())))
                    actions.append(Action(beat: start, on: true, program: program, note: n.note, velocity: velocity))
                    pendingOffs.append(
                        Action(beat: start + n.duration, on: false, program: program, note: n.note, velocity: 0))
                }
            }
        }

        func emitLoop(_ part: PartKind, before limit: Double = .infinity) {
            guard b >= 0 else { return }
            for k in Int(floor(max(a, 0) / bpp))...Int(floor(b / bpp)) {
                let base = Double(k) * bpp
                if base >= limit { break }
                emit(part, base: base)
            }
        }

        switch plan {
        case let .loop(part):
            emitLoop(part)
            if part != .backing { emitLoop(.backing) }
        case let .song(sections):
            let total = Double(sections.count) * bpp
            emitLoop(.backing, before: total)
            let first = Int(floor(max(a, 0) / bpp))
            let last = min(sections.count - 1, Int(floor(b / bpp)))
            if b >= 0, first <= last {
                for i in first...last { emit(sections[i], base: Double(i) * bpp) }
            }
            ended = b >= total + 0.5
        }

        var remaining: [Action] = []
        for off in pendingOffs {
            if off.beat <= b { actions.append(off) } else { remaining.append(off) }
        }
        pendingOffs = remaining
        actions.sort { $0.beat != $1.beat ? $0.beat < $1.beat : (!$0.on && $1.on) }  // note-offs first
        firedNotes += actions.filter(\.on).count

        if recordingPart != nil {
            status.state = b < 0 ? .countIn : .recording
        } else {
            status.state = .playing
        }
        switch plan {
        case let .loop(part): status.part = part
        case .song: status.isSong = true
        }
        status.beat = b
        if status.state != lastPosted.state || floor(status.beat) != floor(lastPosted.beat)
            || status.part != lastPosted.part || status.isSong != lastPosted.isSong {
            lastPosted = status
            post = true
        }
        for action in actions where action.on {
            maxLateMs = max(maxLateMs, (b - action.beat) * 60 / song.bpm * 1000)
        }
        lock.unlock()

        for accent in clicks { engine.click(accent: accent) }
        for action in actions {
            engine.playNote(on: action.on, program: action.program, note: action.note, velocity: action.velocity)
        }
        if post { DispatchQueue.main.async { [weak self] in self?.onStatus?(status) } }
        if let committed {
            save(committed)
            DispatchQueue.main.async { [weak self] in self?.onSong?(committed) }
        }
        if ended { stop(fromTick: true) }
    }
}
