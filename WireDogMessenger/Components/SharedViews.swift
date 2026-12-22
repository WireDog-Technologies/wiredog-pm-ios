import CoreImage.CIFilterBuiltins
import MessageUI
import SwiftUI

// MARK: - QR code

/// White card holding a QR code generated on the device.
struct QRCard: View {
    let payload: String
    var side: CGFloat

    var body: some View {
        Group {
            if let image = Self.makeImage(payload) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Color.white
            }
        }
        .padding(10)
        .frame(width: side, height: side)
        .background(.white, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityLabel("QR code")
    }

    static func makeImage(_ payload: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Recovery Key words

struct WordCell: View {
    /// `current` is the empty cell the next word goes into: a soft outline, so the person can see where they are.
    enum Style { case filled, empty, partial, wrong, current }

    let number: Int
    let word: String
    var style: Style = .filled

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number)")
                .wdMono(12)
                .foregroundStyle(WD.text2)
                .frame(width: 20, alignment: .trailing)
            Text(word)
                .wdMono(14)
                .foregroundStyle(style == .wrong ? Color(hex: 0xFF8A7D) : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(minHeight: 30)
        .background(background, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(borderColor, style: StrokeStyle(lineWidth: 1, dash: style == .empty ? [4, 3] : []))
        }
    }

    private var background: Color {
        switch style {
        case .filled, .partial: return WD.secondary
        case .current: return WD.blue.opacity(0.08)
        case .empty: return .clear
        case .wrong: return WD.red.opacity(0.14)
        }
    }

    private var borderColor: Color {
        switch style {
        case .filled: return .clear
        case .empty: return WD.border
        case .partial: return WD.blue
        case .current: return WD.blue.opacity(0.55)
        case .wrong: return WD.red
        }
    }
}

/// Numbered words, three per row.
struct WordGrid: View {
    let words: [String]

    static let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        LazyVGrid(columns: Self.columns, spacing: 8) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                WordCell(number: index + 1, word: word)
            }
        }
    }
}

// MARK: - Camera viewfinder

/// Four white corners framing the QR scanner.
struct Viewfinder: View {
    var side: CGFloat = 260

    var body: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { corner in
                Corner()
                    .stroke(.white, lineWidth: 4)
                    .frame(width: 44, height: 44)
                    .rotationEffect(.degrees(Double(corner) * 90))
                    .offset(x: (corner == 0 || corner == 3 ? -1 : 1) * (side - 44) / 2,
                            y: (corner < 2 ? -1 : 1) * (side - 44) / 2)
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel("Camera viewfinder")
    }

    /// Top-left corner; rotated for the other three.
    private struct Corner: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + 2, y: rect.minY + 14))
            path.addQuadCurve(to: CGPoint(x: rect.minX + 14, y: rect.minY + 2),
                              control: CGPoint(x: rect.minX + 2, y: rect.minY + 2))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 2))
            return path
        }
    }
}

// MARK: - System share sheet

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // A file made only to be shared (an export) is removed as soon as the sheet closes, whatever the person chose.
        let files = items.compactMap { $0 as? URL }
        controller.completionWithItemsHandler = { _, _, _, _ in files.forEach(TempFiles.remove) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Mail composer


/// The system email sheet, filled in. The person reads it and taps Send themselves.
struct MailComposer: UIViewControllerRepresentable {
    static var available: Bool { MFMailComposeViewController.canSendMail() }

    let to: String
    let subject: String
    let body: String
    var attachment: URL?
    var done: () -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([to])
        mail.setSubject(subject)
        mail.setMessageBody(body, isHTML: false)
        if let attachment, let data = try? Data(contentsOf: attachment) {
            mail.addAttachmentData(data, mimeType: "text/plain", fileName: attachment.lastPathComponent)
        }
        return mail
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) { done() }
    }
}
