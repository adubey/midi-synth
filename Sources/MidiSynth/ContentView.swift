import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: SynthModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }

            HStack(alignment: .firstTextBaseline, spacing: 20) {
                Picker("Instrument", selection: $model.program) {
                    ForEach(GMInstruments.families, id: \.name) { family in
                        Section(family.name) {
                            ForEach(family.programs, id: \.self) { program in
                                Text("\(program + 1). \(GMInstruments.names[program])").tag(program)
                            }
                        }
                    }
                }
                .frame(maxWidth: 320)

                HStack {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $model.volume, in: 0...1).frame(width: 120)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }

                HStack {
                    Text("Touch").foregroundStyle(.secondary)
                    Text("Fixed").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $model.touch, in: 0...1).frame(width: 100)
                    Text("Full").font(.caption).foregroundStyle(.secondary)
                }

                Spacer()

                Button("All Notes Off", action: model.panic)
                    .keyboardShortcut(".", modifiers: .command)
            }

            HStack(spacing: 6) {
                Image(systemName: "pianokeys")
                    .foregroundStyle(model.sources.isEmpty ? Color.secondary : Color.green)
                Text(model.sources.isEmpty
                     ? "No MIDI devices connected"
                     : model.sources.joined(separator: ", "))
                    .lineLimit(1)
                Spacer()
                Text(model.lastEvent)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Presets").font(.callout.weight(.medium))
                    if let step = model.learnStep {
                        Text("Press hardware button \(step + 1) of 8…").font(.callout).foregroundStyle(.orange)
                        Button("Done", action: model.cancelLearning)
                    } else {
                        Button("Learn Buttons", action: model.startLearning)
                        if model.buttonCCs.contains(-1) {
                            Text("Click Learn, then press buttons 1–8 on the controller")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack(spacing: 8) {
                    ForEach(0..<8, id: \.self) { i in
                        VStack(spacing: 3) {
                            Button("\(i + 1)") { model.selectPreset(i) }
                                .buttonStyle(.borderedProminent)
                                .tint(model.activePreset == i ? .accentColor : .gray)
                            Picker("Preset \(i + 1)", selection: $model.presets[i]) {
                                ForEach(0..<128, id: \.self) { Text(GMInstruments.names[$0]).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 112)
                        }
                    }
                }
            }

            KeyboardView(
                notes: 36...96,
                activeNotes: model.activeNotes,
                onPress: { model.mouseDown($0) },
                onRelease: { model.mouseUp($0) }
            )
            .frame(height: 110)

            Text("Computer keys: A W S E D F T G Y H U J K O L P ;  ·  Z / X octave (C\(model.octave))  ·  Space = play/stop  ·  MIDI channel 10 plays drums")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            SequencerView()
        }
        .padding(18)
        .frame(width: 980)
    }
}
