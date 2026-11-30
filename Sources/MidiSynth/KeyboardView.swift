import SwiftUI

/// A clickable piano keyboard that also lights up notes coming from MIDI.
/// `onPress` fires repeatedly while a key is dragged, so the receiver must ignore repeats.
struct KeyboardView: View {
    let notes: ClosedRange<Int>
    let activeNotes: Set<Int>
    let onPress: (Int) -> Void
    let onRelease: (Int) -> Void

    private static func isBlack(_ note: Int) -> Bool {
        [1, 3, 6, 8, 10].contains(note % 12)
    }

    var body: some View {
        GeometryReader { geo in
            let whites = notes.filter { !Self.isBlack($0) }
            let blacks = notes.filter { Self.isBlack($0) }
            let whiteWidth = geo.size.width / CGFloat(whites.count)
            let blackWidth = whiteWidth * 0.6

            ZStack(alignment: .topLeading) {
                ForEach(Array(whites.enumerated()), id: \.element) { index, note in
                    KeyView(note: note, isBlack: false, isActive: activeNotes.contains(note),
                            onPress: onPress, onRelease: onRelease)
                        .frame(width: whiteWidth, height: geo.size.height)
                        .offset(x: CGFloat(index) * whiteWidth)
                }
                ForEach(blacks, id: \.self) { note in
                    let leftWhite = whites.firstIndex(of: note - 1) ?? 0
                    KeyView(note: note, isBlack: true, isActive: activeNotes.contains(note),
                            onPress: onPress, onRelease: onRelease)
                        .frame(width: blackWidth, height: geo.size.height * 0.62)
                        .offset(x: CGFloat(leftWhite + 1) * whiteWidth - blackWidth / 2)
                }
            }
        }
    }
}

private struct KeyView: View {
    let note: Int
    let isBlack: Bool
    let isActive: Bool
    let onPress: (Int) -> Void
    let onRelease: (Int) -> Void

    var body: some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
        shape
            .fill(fill)
            .overlay(shape.stroke(Color.black.opacity(0.35), lineWidth: 1))
            .overlay(alignment: .bottom) {
                if note % 12 == 0 {
                    Text(noteName(UInt8(note)))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                }
            }
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in onPress(note) }  // fires repeatedly; receiver de-duplicates
                    .onEnded { _ in onRelease(note) }
            )
    }

    private var fill: Color {
        if isActive { return isBlack ? Color.accentColor.opacity(0.85) : Color.accentColor.opacity(0.55) }
        return isBlack ? Color(white: 0.12) : Color(white: 0.97)
    }
}
