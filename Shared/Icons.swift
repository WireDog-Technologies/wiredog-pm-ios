import SwiftUI

/// The design uses a line-icon sprite; these are the closest SF Symbols.
enum Icon: String, CaseIterable {
    case chat = "message"
    case phone = "phone"
    case at = "at"
    case gear = "gearshape"
    case compose = "square.and.pencil"
    case search = "magnifyingglass"
    case chevronRight = "chevron.right"
    case chevronLeft = "chevron.left"
    case chevronUp = "chevron.up"
    case check = "checkmark"
    case more = "ellipsis"
    case lock = "lock"
    case faceID = "faceid"
    case touchID = "touchid"
    case qr = "qrcode"
    case share = "square.and.arrow.up"
    case copy = "doc.on.doc"
    case camera = "camera"
    case mic = "mic"
    case send = "arrow.up"
    case video = "video"
    case micOff = "mic.slash"
    case speaker = "speaker.wave.2"
    case hangUp = "phone.down.fill"
    case shuffle = "shuffle"
    case eye = "eye"
    case bell = "bell"
    case shield = "shield"
    case devices = "laptopcomputer.and.iphone"
    case key = "key"
    case backup = "icloud.and.arrow.up"
    case info = "info.circle"
    case help = "questionmark.circle"
    case pin = "pin"
    case mute = "bell.slash"
    case block = "nosign"
    case flag = "flag"
    case trash = "trash"
    case edit = "pencil"
    case reply = "arrowshape.turn.up.left"
    case smile = "face.smiling"
    case user = "person"
    case users = "person.2"
    case link = "link"
    case timer = "timer"
    case close = "xmark"
    case image = "photo"
    case file = "doc"
    case play = "play.fill"
    case pause = "pause.fill"
    case stop = "stop.fill"
    case headphones = "headphones"
    case infinity = "infinity"
    case flashOn = "bolt.fill"
    case flashOff = "bolt.slash.fill"
    case download = "arrow.down.to.line"
    case arrowUpRight = "arrow.up.right"
    case arrowDownLeft = "arrow.down.left"
    case retry = "arrow.clockwise"
    case plus = "plus"
    case minus = "minus"
    case warning = "exclamationmark.triangle"
    case checkCircle = "checkmark.circle"
    case eyeOff = "eye.slash"
    case flipCamera = "arrow.triangle.2.circlepath.camera"
    case laptop = "laptopcomputer"
    case tablet = "ipad"
    case iphone = "iphone"
}

/// An icon in a square box of the design's size.
struct WDIcon: View {
    let icon: Icon
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    /// What VoiceOver says. Nil means the icon is decoration and is skipped.
    private let label: String?

    init(_ icon: Icon, _ size: CGFloat = 24, weight: Font.Weight = .regular, label: String? = nil) {
        self.icon = icon
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.label = label
    }

    var body: some View {
        Image(systemName: icon.rawValue)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .fontWeight(weight)
            .frame(width: size * 0.84, height: size * 0.84)
            .frame(width: size, height: size)
            .accessibilityHidden(label == nil)
            .accessibilityLabel(Text(label ?? ""))
    }
}
