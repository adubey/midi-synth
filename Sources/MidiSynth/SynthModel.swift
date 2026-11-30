import AppKit
import Foundation
import UniformTypeIdentifiers
import Combine

@MainActor
final class SynthModel: ObservableObject {
    @Published private(set) var sources: [String] = []
    @Published private(set) var activeNotes: Set<Int> = []
    @Published private(set) var lastEvent = "Waiting for MIDI…"
    @Published private(set) var errorMessage: String?
    @Published var octave = 4 {
        didSet { octave = min(max(octave, 1), 7) }
    }
    @Published var program = 0 {
        didSet { if program != oldValue { engine?.setProgram(program) } }
    }
    /// 0 = fixed velocity, 1 = full controller range.
    @Published var touch: Double = 0.5 {
        didSet { engine?.touchSensitivity = Float(touch) }
    }
    /// Instrument (GM program) for each of the 8 preset slots.
    @Published var presets: [Int] = [0, 4, 16, 24, 32, 48, 80, 88] {
        didSet {
            UserDefaults.standard.set(presets, forKey: "presets")
            if let active = activePreset, presets[active] != program { program = presets[active] }
        }
    }
    /// MIDI CC number sent by each hardware button; -1 means not assigned yet.
    @Published private(set) var buttonCCs = [Int](repeating: -1, count: 8)
    @Published private(set) var learnStep: Int?
    @Published private(set) var activePreset: Int?

    @Published var volume: Double = 0.8 {
        didSet { engine?.volume = Float(volume) }
    }

    // Sequencer
    @Published private(set) var song = Song()
    @Published var selectedPart: PartKind = .verse
    @Published private(set) var status = SequencerStatus()
    private var sequencer: Sequencer?

    // Hardware control buttons
    @Published private(set) var controlLabels: [ControlAction: String] = [:]
    @Published private(set) var learningAction: ControlAction?
    private let controls = ControlMap()
    private var learnQueue: [ControlAction] = []

    private var engine: SynthEngine?
    private var midi: MIDIInput?
    private var keyMonitor: Any?
    private var heldComputerKeys: [String: Int] = [:]
    private var mouseHeldNotes = Set<Int>()
    private let logEvents = ProcessInfo.processInfo.environment["MIDISYNTH_LOG"] == "1"

    init() {
        controlLabels = controls.labels()
        let defaults = UserDefaults.standard
        if let saved = defaults.array(forKey: "presets") as? [Int], saved.count == 8 { presets = saved }
        if let saved = defaults.array(forKey: "buttonCCs") as? [Int], saved.count == 8 { buttonCCs = saved }
        do {
            let engine = try SynthEngine()
            engine.volume = Float(volume)
            engine.touchSensitivity = Float(touch)
            self.engine = engine

            let sequencer = Sequencer(engine: engine)
            sequencer.onStatus = { [weak self] in self?.status = $0 }
            sequencer.onSong = { [weak self] in self?.song = $0 }
            engine.onPlayed = { [weak sequencer] in sequencer?.noteEvent($0) }
            song = sequencer.snapshot()
            self.sequencer = sequencer
            midi = try MIDIInput(
                onEvent: { [weak self, controls] event in
                    switch controls.process(event) {
                    case .pass:
                        engine.handle(event)  // play immediately on the MIDI thread
                        DispatchQueue.main.async { self?.reflect(event) }
                    case .swallow:
                        break
                    case let .fire(action):
                        DispatchQueue.main.async { self?.perform(action) }
                    case .learned:
                        DispatchQueue.main.async { self?.didLearnControl() }
                    }
                },
                onSourcesChanged: { [weak self] names in
                    DispatchQueue.main.async {
                        self?.sources = names
                        self?.log("MIDI sources: \(names)")
                    }
                }
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        installComputerKeyboard()
    }

    // MARK: - Playing from the UI

    func press(_ note: Int, velocity: UInt8 = 100) {
        guard (0...127).contains(note) else { return }
        let event = MIDIEvent.noteOn(channel: 0, note: UInt8(note), velocity: velocity)
        engine?.handle(event)
        reflect(event)
    }

    func release(_ note: Int) {
        guard (0...127).contains(note) else { return }
        let event = MIDIEvent.noteOff(channel: 0, note: UInt8(note))
        engine?.handle(event)
        reflect(event)
    }

    /// On-screen keyboard: called repeatedly during a drag, so only the first call sounds.
    func mouseDown(_ note: Int) {
        guard mouseHeldNotes.insert(note).inserted else { return }
        press(note)
    }

    func mouseUp(_ note: Int) {
        guard mouseHeldNotes.remove(note) != nil else { return }
        release(note)
    }

    // MARK: - Preset buttons

    func selectPreset(_ index: Int) {
        activePreset = index
        program = presets[index]
    }

    /// The next 8 distinct buttons you press become presets 1–8.
    func startLearning() {
        buttonCCs = [Int](repeating: -1, count: 8)
        learnStep = 0
    }

    func cancelLearning() {
        learnStep = nil
        UserDefaults.standard.set(buttonCCs, forKey: "buttonCCs")
    }

    private func handleButton(cc: Int) {
        if let step = learnStep {
            guard !buttonCCs.contains(cc) else { return }
            buttonCCs[step] = cc
            learnStep = step + 1 < 8 ? step + 1 : nil
            if learnStep == nil { UserDefaults.standard.set(buttonCCs, forKey: "buttonCCs") }
        } else if let index = buttonCCs.firstIndex(of: cc) {
            selectPreset(index)
        }
    }

    // MARK: - Sequencer controls

    var isSequencerRunning: Bool { status.state != .stopped }
    var visibleParts: [PartKind] { PartKind.allCases.filter { $0 != .preChorus || song.preChorus } }

    /// Index into the song strip of the section currently playing during "Play Song".
    var activeSectionIndex: Int? {
        guard status.isSong, status.state != .stopped, status.beat >= 0 else { return nil }
        let index = Int(status.beat / Song.beatsPerPart)
        return index < song.arrangement.count ? index : nil
    }

    /// Short text next to the beat blocks: what is playing, or the count-in.
    var statusLabel: String {
        switch status.state {
        case .stopped:
            return "Stopped"
        case .countIn:
            return "Count-in"
        case .playing, .recording:
            let name = status.isSong
                ? (activeSectionIndex.map { song.arrangement[$0].title } ?? "End")
                : (status.part?.title ?? "")
            return status.state == .recording ? "● \(name)" : name
        }
    }

    /// Which of the 16 beat blocks is current (0–15), or nil when stopped. During the count-in this is 0–3.
    var activeBeatBlock: Int? {
        switch status.state {
        case .stopped: return nil
        case .countIn: return max(0, min(3, Int(floor(status.beat)) + Int(Song.beatsPerBar)))
        case .playing, .recording:
            return Int(max(status.beat, 0).truncatingRemainder(dividingBy: Song.beatsPerPart))
        }
    }

    // MARK: - Track selection and volume

    /// The track highlighted in the list; the lower Scene button moves it.
    @Published var selectedTrackID: UUID?

    /// Tracks in the order they are listed: the selected part's, then the Throughout loop's.
    var navigableTracks: [Track] {
        song.tracks(selectedPart) + (selectedPart == .backing ? [] : song.tracks(.backing))
    }

    func selectNextTrack() {
        let tracks = navigableTracks
        guard !tracks.isEmpty else { return }
        let current = tracks.firstIndex { $0.id == selectedTrackID }
        selectedTrackID = tracks[((current ?? -1) + 1) % tracks.count].id
    }

    func setTrackVolume(_ part: PartKind, _ id: UUID, _ volume: Double) {
        if let i = song.tracks[part.rawValue]?.firstIndex(where: { $0.id == id }) {
            song.tracks[part.rawValue]![i].volume = volume
        }
        sequencer?.setTrackVolume(part, id, volume)
    }

    func commitVolumes() { sequencer?.saveNow() }

    // MARK: - Files

    @Published private(set) var fileMessage: String?

    private var songIsEmpty: Bool { song.tracks.values.allSatisfy(\.isEmpty) }

    /// Standard MIDI file of the whole song, for a DAW or notation program.
    func exportMIDI() {
        guard !songIsEmpty else { fileMessage = "Nothing to export yet — record a track first."; return }
        let panel = NSSavePanel()
        panel.title = "Export as MIDI File"
        panel.allowedContentTypes = [UTType(filenameExtension: "mid") ?? .data]
        panel.nameFieldStringValue = "Song.mid"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MIDIFileExport.data(for: song).write(to: url, options: .atomic)
            fileMessage = "Exported \(url.lastPathComponent)"
        } catch {
            fileMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    /// Editable project file that keeps parts, tracks, volumes and mutes.
    func saveProject() {
        let panel = NSSavePanel()
        panel.title = "Save Project"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Song.midisong.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SongFile.encode(song).write(to: url, options: .atomic)
            fileMessage = "Saved \(url.lastPathComponent)"
        } catch {
            fileMessage = "Save failed: \(error.localizedDescription)"
        }
    }

    /// Clears every recorded track (after confirming); tempo, click and quantize settings are kept.
    func newProject() {
        let alert = NSAlert()
        alert.messageText = "Start a new, empty song?"
        alert.informativeText = "All recorded tracks will be removed. Save the project first if you want to keep them."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var fresh = song
        fresh.tracks = [:]
        sequencer?.load(fresh)
        song = fresh
        selectedTrackID = nil
        fileMessage = "Cleared song"
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.title = "Open Project"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try SongFile.decode(Data(contentsOf: url))
            sequencer?.load(loaded)
            song = loaded
            selectedTrackID = nil
            if !loaded.preChorus, selectedPart == .preChorus { selectedPart = .chorus }
            fileMessage = "Opened \(url.lastPathComponent)"
        } catch {
            fileMessage = "Couldn't open that file: it isn't a MidiSynth project."
        }
    }

    func playPart() { sequencer?.playPart(selectedPart) }
    func playSong() { sequencer?.playSong() }
    func recordPart() { sequencer?.record(selectedPart) }
    func stopSequencer() { sequencer?.stop() }
    func toggleTransport() { isSequencerRunning ? stopSequencer() : playPart() }

    private func edit(_ change: (inout Song) -> Void) {
        var copy = song
        change(&copy)
        song = copy
        sequencer?.edit(change)
    }

    func setBPM(_ bpm: Double) {
        song.bpm = bpm
        sequencer?.setBPM(bpm)
    }
    func setClick(_ on: Bool) { edit { $0.click = on } }
    func setQuantize(_ grid: Double) { edit { $0.quantize = grid } }
    func setPreChorus(_ on: Bool) {
        edit { $0.preChorus = on }
        if !on, selectedPart == .preChorus { selectedPart = .chorus }
    }

    func toggleMute(_ part: PartKind, _ id: UUID) {
        edit { song in
            if let i = song.tracks[part.rawValue]?.firstIndex(where: { $0.id == id }) {
                song.tracks[part.rawValue]![i].muted.toggle()
            }
        }
    }

    func deleteTrack(_ part: PartKind, _ id: UUID) {
        edit { $0.tracks[part.rawValue]?.removeAll { $0.id == id } }
    }

    // MARK: - Hardware control buttons

    func perform(_ action: ControlAction) {
        switch action {
        case .playStop: toggleTransport()
        case .playSong: playSong()
        case .stop: stopSequencer()
        case .record:
            if status.state == .recording || status.state == .countIn { stopSequencer() } else { recordPart() }
        case .previousPart: stepPart(-1)
        case .nextPart: stepPart(1)
        case .nextTrack: selectNextTrack()
        case .toggleClick: setClick(!song.click)
        }
    }

    private func stepPart(_ delta: Int) {
        let parts = visibleParts
        let index = parts.firstIndex(of: selectedPart) ?? 0
        selectedPart = parts[(index + delta + parts.count) % parts.count]
    }

    /// Wait for the next hardware button press and assign it to `action`.
    func learnControl(_ action: ControlAction) {
        learnQueue = []
        learningAction = action
        controls.setLearning(action)
    }

    /// Walk through every action in turn; Skip moves on without assigning.
    func learnAllControls() {
        learnQueue = ControlAction.allCases
        advanceControlLearning()
    }

    func skipControlLearning() { advanceControlLearning() }

    func stopControlLearning() {
        learnQueue = []
        advanceControlLearning()
    }

    func clearControl(_ action: ControlAction) {
        controls.clear(action)
        controlLabels = controls.labels()
    }

    func clearAllControls() {
        controls.clearAll()
        controlLabels = controls.labels()
    }

    private func didLearnControl() {
        controlLabels = controls.labels()
        advanceControlLearning()
    }

    private func advanceControlLearning() {
        if learnQueue.isEmpty {
            learningAction = nil
            controls.setLearning(nil)
        } else {
            let next = learnQueue.removeFirst()
            learningAction = next
            controls.setLearning(next)
        }
    }

    func panic() {
        sequencer?.stop()
        engine?.allNotesOff()
        heldComputerKeys.removeAll()
        mouseHeldNotes.removeAll()
        activeNotes.removeAll()
        lastEvent = "All notes off"
    }

    private func log(_ message: String) {
        if logEvents { FileHandle.standardError.write(Data((message + "\n").utf8)) }
    }

    private func reflect(_ event: MIDIEvent) {
        lastEvent = event.description
        log(event.description)
        switch event {
        case let .noteOn(_, note, _): activeNotes.insert(Int(note))
        case let .noteOff(_, note): activeNotes.remove(Int(note))
        case let .controlChange(_, cc, value) where value > 0: handleButton(cc: Int(cc))
        case let .programChange(ch, p) where ch != 9: program = Int(p)
        default: break
        }
    }

    // MARK: - Computer keyboard (A W S E D F T G Y H U J K O L P ;), Z/X = octave down/up

    private static let keyOffsets: [String: Int] = [
        "a": 0, "w": 1, "s": 2, "e": 3, "d": 4, "f": 5, "t": 6, "g": 7, "y": 8, "h": 9,
        "u": 10, "j": 11, "k": 12, "o": 13, "l": 14, "p": 15, ";": 16,
    ]

    private func installComputerKeyboard() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    /// Returns true when the key was consumed.
    private func handleKey(_ event: NSEvent) -> Bool {
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }

        if event.type == .keyDown {
            if event.isARepeat { return Self.keyOffsets[key] != nil || key == " " }
            switch key {
            case " ": toggleTransport(); return true
            case "z": octave -= 1; return true
            case "x": octave += 1; return true
            default: break
            }
            guard let offset = Self.keyOffsets[key] else { return false }
            let note = (octave + 1) * 12 + offset
            heldComputerKeys[key] = note
            press(note)
            return true
        } else {
            guard let note = heldComputerKeys.removeValue(forKey: key) else {
                return Self.keyOffsets[key] != nil
            }
            release(note)
            return true
        }
    }
}
