import CoreMIDI
import Foundation

/// A decoded MIDI 1.0 channel-voice message.
enum MIDIEvent {
    case noteOn(channel: UInt8, note: UInt8, velocity: UInt8)
    case noteOff(channel: UInt8, note: UInt8)
    case controlChange(channel: UInt8, controller: UInt8, value: UInt8)
    case programChange(channel: UInt8, program: UInt8)
    case pitchBend(channel: UInt8, value: UInt16)

    var description: String {
        switch self {
        case let .noteOn(ch, note, vel): "Ch \(ch + 1)  Note On   \(noteName(note))  vel \(vel)"
        case let .noteOff(ch, note): "Ch \(ch + 1)  Note Off  \(noteName(note))"
        case let .controlChange(ch, cc, val): "Ch \(ch + 1)  CC \(cc) = \(val)"
        case let .programChange(ch, p): "Ch \(ch + 1)  Program \(Int(p) + 1)"
        case let .pitchBend(ch, v): "Ch \(ch + 1)  Pitch Bend \(Int(v) - 8192)"
        }
    }
}

func noteName(_ note: UInt8) -> String {
    let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    return "\(names[Int(note) % 12])\(Int(note) / 12 - 1)"
}

enum MIDIInputError: Error, LocalizedError {
    case coreMIDI(String, OSStatus)
    var errorDescription: String? {
        switch self {
        case let .coreMIDI(what, status): "\(what) failed (OSStatus \(status))"
        }
    }
}

/// Listens to every connected MIDI source and reconnects when devices are plugged in or removed.
final class MIDIInput {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var connected = Set<MIDIEndpointRef>()
    private let onEvent: (MIDIEvent) -> Void
    private let onSourcesChanged: ([String]) -> Void

    /// - Parameters:
    ///   - onEvent: Called on CoreMIDI's high-priority receive thread. Keep it fast.
    ///   - onSourcesChanged: Called on the thread that created this object (normally main).
    init(onEvent: @escaping (MIDIEvent) -> Void, onSourcesChanged: @escaping ([String]) -> Void) throws {
        self.onEvent = onEvent
        self.onSourcesChanged = onSourcesChanged

        var status = MIDIClientCreateWithBlock("MidiSynth" as CFString, &client) { [weak self] notification in
            if notification.pointee.messageID == .msgSetupChanged {
                self?.refreshConnections()
            }
        }
        guard status == noErr else { throw MIDIInputError.coreMIDI("MIDIClientCreate", status) }

        status = MIDIInputPortCreateWithProtocol(client, "MidiSynth Input" as CFString, ._1_0, &port) {
            [weak self] eventList, _ in
            self?.receive(eventList)
        }
        guard status == noErr else { throw MIDIInputError.coreMIDI("MIDIInputPortCreate", status) }

        refreshConnections()
    }

    deinit {
        MIDIPortDispose(port)
        MIDIClientDispose(client)
    }

    private func refreshConnections() {
        var current = Set<MIDIEndpointRef>()
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(i)
            guard source != 0 else { continue }
            current.insert(source)
            names.append(Self.displayName(of: source))
            if !connected.contains(source) {
                MIDIPortConnectSource(port, source, nil)
            }
        }
        for gone in connected.subtracting(current) {
            MIDIPortDisconnectSource(port, gone)
        }
        connected = current
        onSourcesChanged(names)
    }

    private static func displayName(of endpoint: MIDIEndpointRef) -> String {
        var name: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let name {
            return name.takeRetainedValue() as String
        }
        return "Unknown device"
    }

    // MARK: - Universal MIDI Packet parsing

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \.words)!
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            let words = UnsafeRawPointer(packet).advanced(by: wordsOffset).assumingMemoryBound(to: UInt32.self)
            var i = 0
            while i < count {
                let word = words[i]
                let messageType = word >> 28
                if messageType == 0x2, let event = Self.decodeMIDI1ChannelVoice(word) {
                    onEvent(event)
                }
                i += Self.wordLength(ofMessageType: messageType)
            }
        }
    }

    private static func wordLength(ofMessageType mt: UInt32) -> Int {
        switch mt {
        case 0x0, 0x1, 0x2, 0x6, 0x7: 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: 2
        case 0xB, 0xC: 3
        default: 4
        }
    }

    private static func decodeMIDI1ChannelVoice(_ word: UInt32) -> MIDIEvent? {
        let status = UInt8((word >> 20) & 0xF)
        let channel = UInt8((word >> 16) & 0xF)
        let data1 = UInt8((word >> 8) & 0x7F)
        let data2 = UInt8(word & 0x7F)
        switch status {
        case 0x8: return .noteOff(channel: channel, note: data1)
        case 0x9:
            return data2 == 0
                ? .noteOff(channel: channel, note: data1)
                : .noteOn(channel: channel, note: data1, velocity: data2)
        case 0xB: return .controlChange(channel: channel, controller: data1, value: data2)
        case 0xC: return .programChange(channel: channel, program: data1)
        case 0xE: return .pitchBend(channel: channel, value: UInt16(data2) << 7 | UInt16(data1))
        default: return nil
        }
    }
}
