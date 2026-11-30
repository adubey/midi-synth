import Foundation

/// Things a hardware button can do in the app.
enum ControlAction: String, CaseIterable, Codable, Identifiable {
    case playStop, playSong, stop, record, previousPart, nextPart, nextTrack, toggleClick

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playStop: "Play / Stop part"
        case .playSong: "Play song"
        case .stop: "Stop"
        case .record: "Record"
        case .previousPart: "Previous part"
        case .nextPart: "Next part"
        case .nextTrack: "Next track"
        case .toggleClick: "Click on/off"
        }
    }
}

/// One physical button: a note or a controller (CC) on a given MIDI channel.
struct Trigger: Hashable, Codable {
    enum Kind: String, Codable { case note, cc }
    var kind: Kind
    var channel: UInt8
    var number: UInt8

    init?(_ event: MIDIEvent) {
        switch event {
        case let .noteOn(channel, note, _), let .noteOff(channel, note):
            self.init(kind: .note, channel: channel, number: note)
        case let .controlChange(channel, cc, _):
            self.init(kind: .cc, channel: channel, number: cc)
        default:
            return nil
        }
    }

    init(kind: Kind, channel: UInt8, number: UInt8) {
        self.kind = kind
        self.channel = channel
        self.number = number
    }

    var label: String {
        switch kind {
        case .note: "Note \(noteName(number)) ch\(channel + 1)"
        case .cc: "CC \(number) ch\(channel + 1)"
        }
    }
}

/// Maps hardware buttons to actions. Thread-safe: `process` runs on the CoreMIDI thread.
final class ControlMap {
    enum Outcome {
        case pass  // not a control button: play it as music
        case swallow  // a control button's release / repeat: ignore it
        case fire(ControlAction)
        case learned(ControlAction)
    }

    private let lock = NSLock()
    private var map: [Trigger: ControlAction] = [:]
    private var learning: ControlAction?
    private var lastFire: [Trigger: UInt64] = [:]
    private static let defaultsKey = "controlMap"

    /// Novation Launchkey MK2 transport and scene buttons (all send CCs on channel 1).
    private static let launchkeyDefaults: [(cc: UInt8, action: ControlAction)] = [
        (115, .playSong),  // ▶
        (116, .playStop),  // loop
        (114, .stop),  // ■
        (117, .record),  // ●
        (112, .previousPart),  // ⏪
        (113, .nextPart),  // ⏩
        (104, .toggleClick),  // upper scene button
        (105, .nextTrack),  // lower scene button
    ]

    private static let versionKey = "controlMapDefaultsVersion"

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.defaultsKey) {
            if let saved = try? JSONDecoder().decode([String: Trigger].self, from: data) {
                for (key, trigger) in saved {
                    if let action = ControlAction(rawValue: key) { map[trigger] = action }
                }
            }
            // Version 2 added "next recorded part" on the lower scene button; don't override anything the user set.
            if defaults.integer(forKey: Self.versionKey) < 3 {
                let scene = Trigger(kind: .cc, channel: 0, number: 105)
                if map[scene] == nil, !map.values.contains(.nextTrack) { map[scene] = .nextTrack }
                saveLocked()
            }
        } else {
            for (cc, action) in Self.launchkeyDefaults {
                map[Trigger(kind: .cc, channel: 0, number: cc)] = action
            }
            saveLocked()
        }
    }

    func setLearning(_ action: ControlAction?) {
        lock.lock(); defer { lock.unlock() }
        learning = action
    }

    func labels() -> [ControlAction: String] {
        lock.lock(); defer { lock.unlock() }
        return Dictionary(map.map { ($0.value, $0.key.label) }, uniquingKeysWith: { first, _ in first })
    }

    func clear(_ action: ControlAction) {
        lock.lock()
        map = map.filter { $0.value != action }
        saveLocked()
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        map = [:]
        saveLocked()
        lock.unlock()
    }

    func process(_ event: MIDIEvent) -> Outcome {
        guard let trigger = Trigger(event) else { return .pass }
        let isPress: Bool
        switch event {
        case .noteOn: isPress = true
        case let .controlChange(_, _, value): isPress = value > 0
        default: isPress = false
        }

        lock.lock()
        defer { lock.unlock() }

        if let action = learning, isPress {
            map = map.filter { $0.key != trigger && $0.value != action }
            map[trigger] = action
            learning = nil
            saveLocked()
            return .learned(action)
        }
        guard let action = map[trigger] else { return .pass }
        guard isPress else { return .swallow }

        // Buttons that repeat or bounce shouldn't fire twice.
        let now = DispatchTime.now().uptimeNanoseconds
        if let last = lastFire[trigger], now - last < 150_000_000 { return .swallow }
        lastFire[trigger] = now
        return .fire(action)
    }

    private func saveLocked() {
        let encoded = Dictionary(uniqueKeysWithValues: map.map { ($0.value.rawValue, $0.key) })
        if let data = try? JSONEncoder().encode(encoded) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            UserDefaults.standard.set(3, forKey: Self.versionKey)
        }
    }
}
