import SwiftUI

struct SequencerView: View {
    @EnvironmentObject private var model: SynthModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            transportRow
            optionsRow
            songStrip
            Picker("Part", selection: $model.selectedPart) {
                ForEach(model.visibleParts) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            trackList(model.selectedPart)
            if model.selectedPart != .backing { trackList(.backing) }

            Divider()
            controllerButtons
        }
    }

    private var controllerButtons: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Controller buttons").font(.callout.weight(.medium))
                if model.learningAction != nil {
                    Text("Press the button for the highlighted action…")
                        .font(.callout).foregroundStyle(.orange)
                    Button("Skip", action: model.skipControlLearning)
                    Button("Done", action: model.stopControlLearning)
                } else {
                    Button("Learn All", action: model.learnAllControls)
                    Button("Clear All", action: model.clearAllControls)
                        .disabled(model.controlLabels.isEmpty)
                }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4),
                alignment: .leading, spacing: 6
            ) {
                ForEach(ControlAction.allCases) { controlCell($0) }
            }
        }
    }

    private func controlCell(_ action: ControlAction) -> some View {
        let learning = model.learningAction == action
        let label = model.controlLabels[action]
        return HStack(spacing: 4) {
            Text(action.title).font(.caption)
            Button(learning ? "Press…" : (label ?? "Learn")) { model.learnControl(action) }
                .controlSize(.small)
                .tint(learning ? Color.orange : nil)
            if label != nil, !learning {
                Button { model.clearControl(action) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Clear this assignment")
            }
        }
    }

    private var transportRow: some View {
        HStack(spacing: 10) {
            Text("Sequencer").font(.headline)
            Button {
                model.toggleTransport()
            } label: {
                Label(model.isSequencerRunning ? "Stop" : "Play Part",
                      systemImage: model.isSequencerRunning ? "stop.fill" : "play.fill")
            }
            Button(action: model.playSong) { Label("Play Song", systemImage: "play.square.stack") }
            Button(action: model.recordPart) {
                Label("Record \(model.selectedPart.title)", systemImage: "record.circle")
                    .foregroundStyle(.red)
            }
            Spacer()
            Text(model.statusLabel)
                .font(.headline)
                .foregroundStyle(stateColor)
            beatBlocks
        }
    }

    private var stateColor: Color {
        switch model.status.state {
        case .stopped: Color.secondary
        case .countIn: Color.orange
        case .playing: Color.green
        case .recording: Color.red
        }
    }

    /// 16 blocks in four groups of four (one group per bar). The current beat is bright, past beats are dim.
    private var beatBlocks: some View {
        let active = model.activeBeatBlock
        return HStack(spacing: 10) {
            ForEach(0..<4, id: \.self) { bar in
                VStack(spacing: 2) {
                    HStack(spacing: 3) {
                        ForEach(0..<4, id: \.self) { beat in
                            let index = bar * 4 + beat
                            RoundedRectangle(cornerRadius: 3)
                                .fill(stateColor.opacity(blockOpacity(index, active)))
                                .frame(width: 16, height: beat == 0 ? 26 : 20)
                                .frame(height: 26, alignment: .bottom)
                        }
                    }
                    Text("\(bar + 1)").font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func blockOpacity(_ index: Int, _ active: Int?) -> Double {
        guard let active else { return 0.15 }
        if index == active { return 1 }
        return index < active ? 0.4 : 0.15
    }

    private var optionsRow: some View {
        HStack(spacing: 18) {
            Stepper(
                value: Binding(get: { model.song.bpm }, set: { model.setBPM($0) }),
                in: 40...220, step: 1
            ) {
                Text("\(Int(model.song.bpm)) BPM").monospacedDigit()
            }
            Toggle("Click while recording",
                   isOn: Binding(get: { model.song.click }, set: { model.setClick($0) }))
                .toggleStyle(.checkbox)
            Picker("Quantize", selection: Binding(get: { model.song.quantize }, set: { model.setQuantize($0) })) {
                Text("Off").tag(0.0)
                Text("1/8").tag(0.5)
                Text("1/16").tag(0.25)
            }
            .frame(width: 150)
            Toggle("Pre-chorus after verses",
                   isOn: Binding(get: { model.song.preChorus }, set: { model.setPreChorus($0) }))
                .toggleStyle(.checkbox)
            Spacer()
            if let message = model.fileMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Menu {
                Button("Save Project…", action: model.saveProject)
                Button("Open Project…", action: model.openProject)
                Divider()
                Button("Export as MIDI File…", action: model.exportMIDI)
            } label: {
                Label("Save / Export", systemImage: "square.and.arrow.down")
            }
            .fixedSize()
        }
    }

    /// The whole song in order. Click a block to select that part.
    private var songStrip: some View {
        HStack(spacing: 4) {
            Text("Song").font(.caption).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            ForEach(Array(model.song.arrangement.enumerated()), id: \.offset) { index, part in
                Button { model.selectedPart = part } label: {
                    Text(part.short).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(model.activeSectionIndex == index
                      ? Color.green
                      : (model.selectedPart == part ? Color.accentColor : nil))
            }
        }
    }

    @ViewBuilder
    private func trackList(_ part: PartKind) -> some View {
        let tracks = model.song.tracks(part)
        VStack(alignment: .leading, spacing: 4) {
            Text(part == .backing
                 ? "Throughout — loops under every part (bass, drums…)"
                 : "\(part.title) — 4 bars")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if tracks.isEmpty {
                Text("No tracks yet. Press Record to play one in.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            ForEach(tracks) { track in
                HStack(spacing: 8) {
                    Image(systemName: track.isDrums ? "circle.grid.2x2" : "pianokeys")
                        .frame(width: 18)
                        .foregroundStyle(.secondary)
                    Text(track.name)
                    Text("\(track.notes.count) notes").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Slider(
                        value: Binding(get: { track.volume }, set: { model.setTrackVolume(part, track.id, $0) }),
                        in: 0...1.5,
                        onEditingChanged: { if !$0 { model.commitVolumes() } })
                        .controlSize(.small)
                        .frame(width: 130)
                        .help("Track volume")
                    Text("\(Int((track.volume * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                    Toggle("Mute", isOn: Binding(
                        get: { track.muted },
                        set: { _ in model.toggleMute(part, track.id) }))
                        .toggleStyle(.button)
                    Button { model.deleteTrack(part, track.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Delete track")
                }
                .opacity(track.muted ? 0.5 : 1)
                .padding(.vertical, 2)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.accentColor.opacity(model.selectedTrackID == track.id ? 0.22 : 0)))
                .contentShape(Rectangle())
                .onTapGesture { model.selectedTrackID = track.id }
            }
        }
    }
}
