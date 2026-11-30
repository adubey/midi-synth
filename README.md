# MidiSynth

A small native macOS app that listens to any connected MIDI controller and plays it through
Apple's built-in General MIDI sound bank. No dependencies, no bundled samples, ~300 KB.

## Features

- Automatically connects to every MIDI source, including devices hot-plugged while running
- All 128 General MIDI instruments (picker, or Program Change from your controller)
- MIDI channel 10 plays the GM drum kit
- Velocity, sustain pedal / CCs, and pitch bend are forwarded to the sampler
- On-screen keyboard (click to play; lights up incoming notes)
- Computer keyboard: `A W S E D F T G Y H U J K O L P ;`, with `Z` / `X` for octave down / up
- Volume control and **All Notes Off** (⌘.)

## Sequencer

Build a song out of 4-bar parts: **Intro, Verse, Pre-chorus (optional), Chorus, Bridge, Outro**, plus a
**Throughout** part that loops underneath everything (bass, drums…). The song plays
Intro, C, V, C, V, C, Bridge, C, Outro (with the pre-chorus after each verse when enabled).

1. Pick a part, press **Record**. After a one-bar count-in it records one 4-bar pass, then loops it back.
2. Record as many tracks per part as you like. Drum-channel (10) notes become a drum track; everything
   else becomes a track for the instrument selected at the time.
3. Each track has a volume slider (0–150%) and a Mute button, and can be deleted; click a track to highlight it.
   Tracks can't be edited. Notes are quantized (1/16 by default) on recording.
4. **Play Part** loops the selected part with the Throughout loop; **Play Song** plays the whole arrangement.
   `Space` toggles play/stop.

**Controller buttons:** click *Learn All* (or *Learn* on one action), then press the hardware button for each
action — Play/Stop, Play song, Stop, Record, Previous/Next part, Click on/off. Assigned buttons control the app
instead of making sound, and are remembered between launches. A Novation Launchkey MK2 is pre-assigned:
▶ Play song, Loop = Play/Stop part, ■ Stop, ● Record, ⏪/⏩ Previous/Next part, upper Scene button = Click on/off, lower Scene button = highlight the next track.
(The three InControl buttons send no MIDI on that model, so they can't be assigned.)

**Save / Export** (button in the options row, or the File menu):
- *Export as MIDI File…* (⌘E) writes a Standard MIDI File of the whole song in arrangement order, one MIDI track
  per recorded track ("Chorus: Electric Bass 1"), drums on channel 10, section names as markers.
  Muted tracks are left out and track volumes are applied.
- *Save Project…* (⌘S) / *Open Project…* (⌘O) use a readable JSON file that keeps the parts, tracks, volumes,
  mutes and tempo. Each note is `[pitch, velocity, startBeat, durationBeats]` and a part is 16 beats, so the file
  can be edited in a text editor and opened again.

The song is saved automatically to `~/Library/Application Support/MidiSynth/song.json`.

## Build & run

Requires macOS 14+ and the Swift toolchain (Xcode or Command Line Tools).

```sh
swift run                 # quick dev run
./scripts/bundle.sh       # builds build/MidiSynth.app (release, ad-hoc signed)
open build/MidiSynth.app
```

Set `MIDISYNTH_LOG=1` to print incoming MIDI events and device changes to stderr:

```sh
MIDISYNTH_LOG=1 swift run
```

## Layout

| File | Role |
| --- | --- |
| `MIDIInput.swift` | CoreMIDI client; connects all sources, parses Universal MIDI Packets |
| `SynthEngine.swift` | `AVAudioEngine` + two `AVAudioUnitSampler`s (melodic, drums) |
| `SynthModel.swift` | UI state, routing, computer-keyboard input |
| `ContentView.swift`, `KeyboardView.swift` | SwiftUI interface |
| `GMInstruments.swift` | General MIDI program names |
| `SongModel.swift` | Song, parts, tracks and recorded notes (Codable) |
| `Sequencer.swift` | 2 ms clock thread: plays tracks, records and quantizes new ones |
| `SequencerView.swift` | Transport, song strip and track list |

Notes are played directly on CoreMIDI's receive thread for low latency; the UI is updated
asynchronously on the main thread.

Note for Command Line Tools-only setups: SwiftUI macros such as `@State` and `@Observable` need
Xcode's macro plugins, so the code avoids them and uses `ObservableObject` instead.
