import SwiftUI

// MARK: - The emoji this iOS knows

/// The groups on the emoji keyboard.
enum EmojiGroup: String, CaseIterable, Identifiable {
    case people, animals, food, activity, travel, objects, symbols, flags

    var id: String { rawValue }

    var title: String {
        switch self {
        case .people: return "Smileys & People"
        case .animals: return "Animals & Nature"
        case .food: return "Food & Drink"
        case .activity: return "Activity"
        case .travel: return "Travel & Places"
        case .objects: return "Objects"
        case .symbols: return "Symbols"
        case .flags: return "Flags"
        }
    }

    /// The picture on the bar along the bottom.
    var symbol: String {
        switch self {
        case .people: return "face.smiling"
        case .animals: return "pawprint"
        case .food: return "fork.knife"
        case .activity: return "soccerball"
        case .travel: return "car"
        case .objects: return "lightbulb"
        case .symbols: return "heart"
        case .flags: return "flag"
        }
    }
}

/// Every single emoji this version of iOS knows, found from the system's own character data rather than a list kept in the app, so a
/// newer iOS brings newer emoji without an app update. Skin tones and joined sequences (families, couples) are not built here.
/// The groups follow the Unicode blocks, which is close to the emoji keyboard but not the same in every corner.
enum EmojiCatalog {
    struct Item: Hashable {
        let emoji: String
        /// Lower case words to search by: the character's name (or the country's).
        let words: [String]
    }

    private static let people: [ClosedRange<UInt32>] = [0x1F600...0x1F637, 0x1F641...0x1F64F, 0x1F910...0x1F93A, 0x1F970...0x1F97A, 0x1F9D0...0x1F9DF,
        0x1F440...0x1F450, 0x1F466...0x1F487, 0x1F47A...0x1F480, 0x1F4AA...0x1F4AA, 0x1F574...0x1F57A, 0x1F590...0x1F596, 0x1F6B4...0x1F6B6,
        0x1F6C0...0x1F6C0, 0x1F6CC...0x1F6CC, 0x1F9B0...0x1F9B9, 0x1F9CD...0x1F9CF, 0x1FAC0...0x1FAC5, 0x1FAE0...0x1FAF8, 0x261D...0x261D, 0x270A...0x270D,
        0x1F4A9...0x1F4A9, 0x1F9E0...0x1F9E0, 0x1F441...0x1F441, 0x1F5E3...0x1F5E3]
    private static let animals: [ClosedRange<UInt32>] = [0x1F400...0x1F43F, 0x1F980...0x1F9AE, 0x1F331...0x1F344, 0x1F338...0x1F33C, 0x1F490...0x1F490,
        0x1F638...0x1F640, 0x1F648...0x1F64A, 0x1F577...0x1F578, 0x1F54A...0x1F54A, 0x1F9A0...0x1F9A0, 0x1FAB0...0x1FAB6, 0x1FAB7...0x1FABD,
        0x1F332...0x1F335, 0x1F9B4...0x1F9B4, 0x1F4AE...0x1F4AE, 0x1F3F5...0x1F3F5, 0x1F33E...0x1F33F]
    private static let food: [ClosedRange<UInt32>] = [0x1F345...0x1F37F, 0x1F32D...0x1F32F, 0x1F950...0x1F96B, 0x1F9C0...0x1F9C2, 0x1F9C3...0x1F9CB,
        0x1F96C...0x1F96F, 0x1FAD0...0x1FADB, 0x1F9C6...0x1F9C6, 0x1F952...0x1F952, 0x2615...0x2615]
    private static let activity: [ClosedRange<UInt32>] = [0x1F380...0x1F393, 0x1F3A0...0x1F3CA, 0x1F3CB...0x1F3D3, 0x1F3F8...0x1F3F9, 0x1F93B...0x1F93E,
        0x1F945...0x1F94F, 0x26BD...0x26BE, 0x26F3...0x26F3, 0x26F8...0x26F8, 0x1F3AE...0x1F3B3, 0x1F9E9...0x1F9E9, 0x1FA80...0x1FA81, 0x1F004...0x1F004,
        0x1F0CF...0x1F0CF, 0x1F3A8...0x1F3AD, 0x1F9FF...0x1F9FF, 0x1F3AF...0x1F3AF, 0x1FA84...0x1FA86, 0x1F3C6...0x1F3C6]
    private static let travel: [ClosedRange<UInt32>] = [0x1F300...0x1F32C, 0x1F3D4...0x1F3DF, 0x1F3E0...0x1F3F0, 0x1F680...0x1F6C5, 0x1F6D0...0x1F6D2,
        0x1F6E0...0x1F6FF, 0x1F30D...0x1F310, 0x1F311...0x1F320, 0x2600...0x2603, 0x26C4...0x26C5, 0x26EA...0x26F2, 0x26F4...0x26F5, 0x26FA...0x26FD,
        0x2708...0x2708, 0x2693...0x2693, 0x1F550...0x1F567, 0x231A...0x231B, 0x23F0...0x23F3, 0x26A1...0x26A1, 0x2744...0x2744, 0x1F6A5...0x1F6A8]
    private static let objects: [ClosedRange<UInt32>] = [0x1F4A1...0x1F4A1, 0x1F4B0...0x1F4FF, 0x1F3BC...0x1F3BC, 0x1F3B5...0x1F3B6, 0x1F507...0x1F515,
        0x1F516...0x1F53D, 0x1F56F...0x1F573, 0x1F579...0x1F58F, 0x1F597...0x1F5FF, 0x1F9E2...0x1F9F8, 0x1F9FA...0x1F9FE, 0x1FA70...0x1FA7C,
        0x1FA90...0x1FAAF, 0x1FAB8...0x1FABF, 0x2328...0x2328, 0x260E...0x260E, 0x2699...0x2699, 0x2702...0x2702, 0x2709...0x2709, 0x270F...0x2712,
        0x1F489...0x1F48A, 0x1F6D3...0x1F6DF, 0x1F9AF...0x1F9AF, 0x1F9E7...0x1F9E7, 0x23F8...0x23FA]
    // Anything left is a symbol: hearts, arrows, signs, shapes, marks.

    private static func group(for value: UInt32) -> EmojiGroup {
        func hit(_ ranges: [ClosedRange<UInt32>]) -> Bool { ranges.contains { $0.contains(value) } }
        if hit(people) { return .people }
        if hit(animals) { return .animals }
        if hit(food) { return .food }
        if hit(activity) { return .activity }
        if hit(travel) { return .travel }
        if hit(objects) { return .objects }
        return .symbols
    }

    /// Whether the scalar is worth listing alone.
    private static func listable(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        guard scalar.properties.isEmoji, value >= 0x203C else { return false }
        // Pieces that only make sense inside another emoji: skin tone swatches, regional letters.
        if (0x1F3FB...0x1F3FF).contains(value) || (0x1F1E6...0x1F1FF).contains(value) { return false }
        // The flags that are not countries are listed with the other flags.
        if [0x1F3C1, 0x1F6A9, 0x1F3F4, 0x1F3F3].contains(value) { return false }
        return true
    }

    private static func text(for scalar: Unicode.Scalar) -> String {
        // An emoji that would otherwise show as a plain symbol is asked to show as a picture.
        scalar.properties.isEmojiPresentation ? String(scalar) : String(scalar) + "\u{FE0F}"
    }

    private static func words(_ name: String) -> [String] {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The emoji in each group, in Unicode order.
    static let groups: [(group: EmojiGroup, items: [Item])] = {
        let blocks: [ClosedRange<UInt32>] = [0x1F600...0x1F64F, 0x1F900...0x1F9FF, 0x1FA70...0x1FAFF, 0x1F300...0x1F5FF, 0x1F680...0x1F6FF,
                                             0x2600...0x27BF, 0x2B00...0x2BFF, 0x2300...0x23FF, 0x2190...0x21FF, 0x1F004...0x1F004,
                                             0x1F0CF...0x1F0CF, 0x1F170...0x1F251, 0x203C...0x203C, 0x2049...0x2049, 0x2139...0x2139,
                                             0x24C2...0x24C2, 0x25AA...0x25FE, 0x3030...0x3030, 0x303D...0x303D, 0x3297...0x3299]
        var seen = Set<String>()
        var buckets: [EmojiGroup: [Item]] = [:]
        for block in blocks {
            for value in block {
                guard let scalar = Unicode.Scalar(value), listable(scalar) else { continue }
                let shown = text(for: scalar)
                guard seen.insert(shown).inserted else { continue }
                buckets[group(for: value), default: []].append(Item(emoji: shown, words: words(scalar.properties.name ?? "")))
            }
        }
        // Flags: one for every country and territory the system knows by name, as its two regional letters.
        var flags: [Item] = []
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            let code = region.identifier.uppercased()
            guard let name = Locale.current.localizedString(forRegionCode: code) else { continue }
            let letters = code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }
            guard letters.count == 2 else { continue }
            flags.append(Item(emoji: String(String.UnicodeScalarView(letters)), words: words(name) + ["flag"]))
        }
        flags.sort { $0.words.joined() < $1.words.joined() }
        // Flags that are not countries.
        for value: UInt32 in [0x1F3C1, 0x1F6A9, 0x1F3F4, 0x1F3F3] {
            if let scalar = Unicode.Scalar(value) {
                flags.insert(Item(emoji: text(for: scalar), words: words(scalar.properties.name ?? "") + ["flag"]), at: 0)
            }
        }
        buckets[.flags] = flags
        return EmojiGroup.allCases.map { ($0, buckets[$0] ?? []) }
    }()

    /// Every emoji, group after group.
    static let all: [String] = groups.flatMap { $0.items.map(\.emoji) }

    private static func stem(_ word: String) -> String {
        for ending in ["ing", "ed", "es", "s", "e"] where word.count > ending.count + 2 && word.hasSuffix(ending) {
            return String(word.dropLast(ending.count))
        }
        return word
    }

    /// Emoji whose name has a word starting with each word typed, so "heart eyes" and "smile" both find what a person means.
    static func search(_ query: String) -> [Item] {
        let typed = words(query).map(stem).filter { !$0.isEmpty }
        guard !typed.isEmpty else { return [] }
        var found: [Item] = []
        for (_, items) in groups {
            for item in items {
                let stems = item.words.map(stem)
                if typed.allSatisfy({ word in stems.contains { $0.hasPrefix(word) } }) { found.append(item) }
            }
        }
        return found
    }
}

/// The emoji chosen lately, newest first, kept on this phone.
enum EmojiRecents {
    private static let key = "recentReactions"
    static let most = 24

    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ emoji: String) {
        var list = all.filter { $0 != emoji }
        list.insert(emoji, at: 0)
        UserDefaults.standard.set(Array(list.prefix(most)), forKey: key)
    }
}

// MARK: - The picker

/// Choosing any emoji as a reaction: a search box, the emoji in groups, and a bar to jump between the groups.
struct EmojiPickerSheet: View {
    var onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var recents = EmojiRecents.all
    @State private var current = "recents"
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 8)

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            ScrollViewReader { scroll in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        if searching { results } else { sections }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    if !searching { groupBar(scroll) }
                }
            }
        }
        .foregroundStyle(.white)
        .background(WD.bg.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationBackground(WD.bg)
        .presentationDragIndicator(.visible)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(WD.text2)
            TextField("Search", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if searching {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(WD.text2) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(WD.card, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 8)
    }

    private var results: some View {
        let found = EmojiCatalog.search(query)
        return Group {
            if found.isEmpty {
                Text("No emoji found").wdFont(16).foregroundStyle(WD.text2).padding(.top, 40)
            } else {
                LazyVGrid(columns: columns, spacing: 4) { ForEach(found, id: \.self) { cell($0.emoji) } }
                    .padding(.horizontal, 8)
            }
        }
        .padding(.bottom, 24)
    }

    private var sections: some View {
        LazyVStack(alignment: .leading, spacing: 6, pinnedViews: []) {
            if !recents.isEmpty {
                header("Recents").id("recents")
                LazyVGrid(columns: columns, spacing: 4) { ForEach(recents, id: \.self) { cell($0) } }
                    .padding(.horizontal, 8)
            }
            ForEach(EmojiCatalog.groups, id: \.group) { entry in
                if !entry.items.isEmpty {
                    header(entry.group.title).id(entry.group.id)
                    LazyVGrid(columns: columns, spacing: 4) { ForEach(entry.items, id: \.self) { cell($0.emoji) } }
                        .padding(.horizontal, 8)
                }
            }
        }
        .padding(.bottom, 110)
    }

    private func header(_ title: String) -> some View {
        Text(title).wdFont(16, .semibold).foregroundStyle(WD.text2).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 2)
    }

    private func cell(_ emoji: String) -> some View {
        Button {
            EmojiRecents.add(emoji)
            onPick(emoji)
            dismiss()
        } label: {
            Text(emoji).font(.system(size: 32)).frame(maxWidth: .infinity, minHeight: 46).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("React with \(emoji)")
    }

    /// The bar along the bottom: recents, then a picture for each group. Tapping one scrolls to it.
    private func groupBar(_ scroll: ScrollViewProxy) -> some View {
        let tabs: [(id: String, symbol: String, label: String)] =
            (recents.isEmpty ? [] : [("recents", "clock", "Recents")])
            + EmojiGroup.allCases.filter { group in EmojiCatalog.groups.first { $0.group == group }?.items.isEmpty == false }
                .map { ($0.id, $0.symbol, $0.title) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(tabs, id: \.id) { tab in
                    Button {
                        current = tab.id
                        withAnimation(.easeOut(duration: 0.25)) { scroll.scrollTo(tab.id, anchor: .top) }
                    } label: {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 22))
                            .frame(width: 48, height: 48)
                            .background(current == tab.id ? WD.secondary : .clear, in: Circle())
                            .foregroundStyle(current == tab.id ? .white : WD.text2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.label)
                }
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 60)
        .background(WD.card, in: Capsule())
        .overlay { Capsule().strokeBorder(WD.border, lineWidth: 1) }
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
    }
}
