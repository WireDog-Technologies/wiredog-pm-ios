import SwiftUI

// MARK: - The keypad

/// A numeric keypad and the dots for what has been typed. The length is not shown beyond the dots.
struct PINPad: View {
    @Binding var entry: String
    var enabled = true
    /// When the number of digits is known, that many dots show and no more can be typed.
    var length: Int?

    private let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["", "0", "⌫"]]

    var body: some View {
        VStack(spacing: 34) {
            HStack(spacing: 16) {
                ForEach(0..<(length ?? max(AppPIN.shortest, entry.count)), id: \.self) { index in
                    Circle()
                        .fill(index < entry.count ? Color.white : Color.clear)
                        .overlay(Circle().strokeBorder(WD.text2, lineWidth: 1.5))
                        .frame(width: 18, height: 18)
                }
            }
            .frame(minHeight: 28)
            .accessibilityElement()
            .accessibilityLabel("\(entry.count) digits entered")
            VStack(spacing: 16) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 16) {
                        ForEach(row, id: \.self) { key in
                            if key.isEmpty { Color.clear.frame(maxWidth: .infinity, minHeight: 72, maxHeight: 72) } else { keyButton(key) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 360)
        .disabled(!enabled)
    }

    private func keyButton(_ key: String) -> some View {
        Button {
            if key == "⌫" { if !entry.isEmpty { entry.removeLast() } }
            else if entry.count < (length ?? AppPIN.longest) { entry.append(key) }
        } label: {
            Text(key == "⌫" ? "" : key)
                .wdFont(30, .semibold)
                .frame(maxWidth: .infinity, minHeight: 72, maxHeight: 72)
                .overlay { if key == "⌫" { Image(systemName: "delete.left").font(.system(size: 22)) } }
                .background(WD.card, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(key == "⌫" ? "Delete" : key)
    }
}
