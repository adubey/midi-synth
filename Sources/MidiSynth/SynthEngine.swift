import AVFoundation
import AudioToolbox
import CoreAudio

/// Plays MIDI events through Apple's built-in General MIDI sound bank.
/// Channel 10 (index 9) goes to a drum kit, every other channel to the selected melodic instrument.
final class SynthEngine {
    static let soundBankURL = URL(
        fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    private let engine = AVAudioEngine()
    private let melodic = AVAudioUnitSampler()
    private let drums = AVAudioUnitSampler()
    private let loadQueue = DispatchQueue(label: "MidiSynth.instrument-loader")
    private var configObserver: NSObjectProtocol?
    private var latencyActivity: NSObjectProtocol?

    /// Instrument most recently selected for live playing (read from the MIDI thread when recording).
    private(set) var liveProgram = 0
    /// Called for every note on/off that is played live, on whichever thread it arrived.
    var onPlayed: ((MIDIEvent) -> Void)?

    /// Extra samplers used by the sequencer, one per instrument (key -1 = drums).
    private let poolLock = NSLock()
    private var pool: [Int: AVAudioUnitSampler] = [:]

    /// 0 = every note plays at a fixed velocity, 1 = the controller's full dynamic range.
    /// Read on the MIDI thread; a stale value for one note is harmless.
    var touchSensitivity: Float = 0.5

    /// Asks the default output device for a small buffer (lower latency, more CPU). Returns the frames used.
    @discardableResult
    static func requestSmallBuffer(frames: UInt32 = 64) -> UInt32? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return nil }

        var range = AudioValueRange()
        size = UInt32(MemoryLayout<AudioValueRange>.size)
        address.mSelector = kAudioDevicePropertyBufferFrameSizeRange
        var value = frames
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &range) == noErr {
            value = min(max(frames, UInt32(range.mMinimum)), UInt32(range.mMaximum))
        }
        address.mSelector = kAudioDevicePropertyBufferFrameSize
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        return status == noErr ? value : nil
    }

    private func scaled(_ velocity: UInt8) -> UInt8 {
        let fixed: Float = 100
        let v = fixed + (Float(velocity) - fixed) * touchSensitivity
        return UInt8(min(max(v.rounded(), 1), 127))
    }

    private let liveLock = NSLock()
    private var held: [UInt8: AVAudioUnitSampler] = [:]
    private lazy var liveSampler: AVAudioUnitSampler = melodic

    init() throws {
        engine.attach(melodic)
        engine.attach(drums)
        engine.connect(melodic, to: engine.mainMixerNode, format: nil)
        engine.connect(drums, to: engine.mainMixerNode, format: nil)
        Self.requestSmallBuffer()
        try engine.start()

        // Stop macOS from throttling timers/threads when the window is in the background.
        latencyActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Real-time MIDI playback")

        // If the sound bank is missing the samplers fall back to a plain sine tone, so still usable.
        try? melodic.loadSoundBankInstrument(
            at: Self.soundBankURL, program: 0,
            bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: UInt8(kAUSampler_DefaultBankLSB))
        try? drums.loadSoundBankInstrument(
            at: Self.soundBankURL, program: 0,
            bankMSB: UInt8(kAUSampler_DefaultPercussionBankMSB), bankLSB: UInt8(kAUSampler_DefaultBankLSB))

        // Restart when the output device changes (e.g. headphones plugged in).
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Self.requestSmallBuffer()
            try? self?.engine.start()
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine.stop()
    }

    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    /// Switches the instrument for *new* notes. Notes already held keep sounding on the sampler they
    /// started on; the new instrument loads in its own sampler off the audio and MIDI threads.
    func setProgram(_ program: Int) {
        let program = min(max(program, 0), 127)
        liveProgram = program
        loadQueue.async { [weak self] in
            guard let self else { return }
            let sampler = self.prepare(program: program)
            self.liveLock.lock()
            if self.liveProgram == program { self.liveSampler = sampler }
            self.liveLock.unlock()
        }
    }

    /// Safe to call from the CoreMIDI receive thread.
    func handle(_ event: MIDIEvent) {
        switch event {
        case let .noteOn(ch, note, vel):
            if ch == 9 {
                drums.startNote(note, withVelocity: scaled(vel), onChannel: 0)
            } else {
                liveLock.lock()
                let target = liveSampler
                if let old = held[note], old !== target { old.stopNote(note, onChannel: 0) }
                held[note] = target
                liveLock.unlock()
                target.startNote(note, withVelocity: scaled(vel), onChannel: 0)
            }
        case let .noteOff(ch, note):
            if ch == 9 {
                drums.stopNote(note, onChannel: 0)
            } else {
                liveLock.lock()
                let target = held.removeValue(forKey: note) ?? liveSampler
                liveLock.unlock()
                target.stopNote(note, onChannel: 0)
            }
        case let .controlChange(ch, cc, value):
            for s in targets(for: ch) { s.sendController(cc, withValue: value, onChannel: 0) }
        case let .pitchBend(ch, value):
            for s in targets(for: ch) { s.sendPitchBend(value, onChannel: 0) }
        case .programChange:
            break  // routed through the model so the UI stays in sync
        }
        switch event {
        case .noteOn, .noteOff: onPlayed?(event)
        default: break
        }
    }

    // MARK: - Sequencer playback

    /// Returns the sampler for an instrument, creating and loading it on first use.
    @discardableResult
    func prepare(program: Int) -> AVAudioUnitSampler {
        poolLock.lock()
        defer { poolLock.unlock() }
        if let existing = pool[program] { return existing }
        let sampler = AVAudioUnitSampler()
        engine.attach(sampler)
        engine.connect(sampler, to: engine.mainMixerNode, format: nil)
        let drums = program < 0
        try? sampler.loadSoundBankInstrument(
            at: Self.soundBankURL, program: UInt8(drums ? 0 : program),
            bankMSB: UInt8(drums ? kAUSampler_DefaultPercussionBankMSB : kAUSampler_DefaultMelodicBankMSB),
            bankLSB: UInt8(kAUSampler_DefaultBankLSB))
        pool[program] = sampler
        return sampler
    }

    func playNote(on: Bool, program: Int, note: UInt8, velocity: UInt8) {
        let sampler = prepare(program: program)
        if on {
            sampler.startNote(note, withVelocity: scaled(velocity), onChannel: 0)
        } else {
            sampler.stopNote(note, onChannel: 0)
        }
    }

    /// Metronome tick (GM hi / low wood block).
    func click(accent: Bool) {
        prepare(program: -1).startNote(accent ? 76 : 77, withVelocity: accent ? 110 : 80, onChannel: 0)
    }

    func stopPlayback() {
        poolLock.lock()
        let samplers = Array(pool.values)
        poolLock.unlock()
        for sampler in samplers {
            sampler.sendController(123, withValue: 0, onChannel: 0)
            for note in UInt8(0)...127 { sampler.stopNote(note, onChannel: 0) }
        }
    }

    func allNotesOff() {
        liveLock.lock(); held.removeAll(); liveLock.unlock()
        poolLock.lock(); let extra = Array(pool.values); poolLock.unlock()
        for sampler in [melodic, drums] + extra {
            sampler.sendController(64, withValue: 0, onChannel: 0)  // release sustain
            sampler.sendController(123, withValue: 0, onChannel: 0)  // all notes off
            for note in UInt8(0)...127 { sampler.stopNote(note, onChannel: 0) }
        }
    }

    /// Samplers that should hear a controller: the current instrument plus any still holding notes.
    private func targets(for channel: UInt8) -> [AVAudioUnitSampler] {
        if channel == 9 { return [drums] }
        liveLock.lock()
        defer { liveLock.unlock() }
        var list = [liveSampler]
        for s in held.values where !list.contains(where: { $0 === s }) { list.append(s) }
        return list
    }
}
