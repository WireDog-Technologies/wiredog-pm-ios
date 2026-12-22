import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The "WireDog PM" choice in any app's Share sheet. The person picks who gets it, adds a message and sends, all here,
/// using the same messaging code as the app. The app adds what was sent to its chats when it next runs.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(WD.bg)
        model.close = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        // Swiping the sheet away while it is sending would stop it half way.
        model.sendingChanged = { [weak self] sending in self?.isModalInPresentation = sending }

        let host = UIHostingController(rootView: ShareRoot(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { await model.start(providers) }
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum Stage: Equatable {
        case loading
        /// Something the person has to know. Closing is the only thing to do.
        case notice(String)
        case locked(usesPIN: Bool)
        case choosing
        case sending
    }

    @Published var stage = Stage.loading { didSet { sendingChanged(stage == .sending) } }
    /// In the order picked.
    @Published var chosen: [UUID] = []
    @Published var previewing = false
    @Published var failedToUnlock = false
    @Published var query = ""
    @Published var caption = ""
    @Published var pinEntry = ""
    @Published var pinMessage = ""
    @Published var problem: String?
    /// A still of each picture and video, by its file name in the share folder.
    @Published var stills: [String: UIImage] = [:]
    /// Profile photos, by account.
    @Published var photos: [String: UIImage] = [:]
    var pinLength: Int? { AppPIN().length }

    var close: () -> Void = {}
    var sendingChanged: (Bool) -> Void = { _ in }

    private let store = ShareStore()
    private var directory = ShareDirectory()
    private var share: PendingShare?

    var texts: [String] { (share?.items ?? []).filter { $0.kind == .text }.map(\.name) }
    var files: [PendingShare.Item] { (share?.items ?? []).filter { $0.kind != .text } }

    var chosenNames: String {
        chosen.compactMap { id in directory.destinations.first { $0.id == id }?.name }.joined(separator: ", ")
    }

    var destinations: [ShareDestination] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return directory.destinations.filter { destination in words.allSatisfy { destination.name.lowercased().contains($0) } }
    }

    func start(_ providers: [NSItemProvider]) async {
        guard ServerConfig.apiBaseURL != nil, !store.wipeRequested, !AppGroup.defaults.bool(forKey: AppGroup.transferKey),
              let saved = store.directory(), saved.available else {
            stage = .notice("Open WireDog Messenger, then share again.")
            return
        }
        directory = saved
        let avatars = FileAvatars()
        for destination in saved.destinations {
            guard let accountID = destination.accountID, let data = avatars.photo(for: accountID) else { continue }
            photos[accountID] = UIImage(data: data)
        }
        guard await copy(providers) else {
            stage = .notice("WireDog Messenger couldn't read what was shared.")
            return
        }
        guard directory.appLock else { stage = .choosing; return }
        // The same lock as the app: sharing must not be a way around it.
        let usesPIN = directory.usesPIN && AppPIN().isSet
        stage = .locked(usesPIN: usesPIN)
        if !usesPIN { await unlockWithDevice() }
    }

    func cancel() {
        if let share { ShareHandoff.finish(share) }
        LogStore.shared.flush()
        close()
    }

    // MARK: Lock

    func unlockWithDevice() async {
        failedToUnlock = false
        if await DeviceAuth.authenticate(reason: "Unlock to share") { stage = .choosing }
        else { failedToUnlock = true }
    }

    func submitPIN() {
        let outcome = AppPIN().check(pinEntry)
        pinEntry = ""
        switch outcome {
        case .ok: stage = .choosing
        case .duress, .erase: erase()
        case .wrong(let left): pinMessage = "That isn't your PIN. \(left) \(left == 1 ? "try" : "tries") left before you have to wait."
        case .locked(let seconds): pinMessage = "Too many wrong tries. Wait \(AccountError.waitText(seconds)) and try again."
        }
    }

    /// The duress PIN: the keys go now, so nothing left on this device can be read, and the app finishes when it next runs.
    /// The sheet just closes.
    private func erase() {
        LocalVault.shared.destroyKey()
        try? KeychainStore().delete()
        AppPIN().removeAll()
        NotificationDirectoryStore().clear()
        store.clear()
        store.wipeRequested = true
        try? FileManager.default.removeItem(at: ShareHandoff.folder)
        LogStore.shared.clear()
        close()
    }

    // MARK: Sending

    func send() async {
        guard let share, let base = ServerConfig.apiBaseURL else { return }
        let targets = directory.destinations.filter { chosen.contains($0.id) }
        guard !targets.isEmpty else { return }
        stage = .sending

        var ready: [PickedFile] = []
        defer { for file in ready { try? FileManager.default.removeItem(at: file.url) } }
        for item in files {
            guard let file = await prepare(item, in: share) else {
                problem = "Something was too large or couldn't be read. The limit is 100 MB. Nothing was sent."
                stage = .choosing
                return
            }
            ready.append(file)
        }
        let note = ([caption.trimmingCharacters(in: .whitespacesAndNewlines)] + texts).filter { !$0.isEmpty }.joined(separator: "\n")
        guard Limits.fits(note) else {
            problem = AccountError.messageTooLong.localizedDescription
            stage = .choosing
            return
        }
        var preview: LinkPreview?
        if ready.isEmpty, directory.linkPreviews, let url = LinkPreviewRules.firstURL(in: note), LinkPreviewRules.isFetchable(url),
           Clean.linkIsShown(url.absoluteString, in: note) {
            preview = await WebLinkPreviews().preview(for: url)
        }

        let accounts = ServerAccounts(baseURL: base)
        let messenger = ServerMessenger(accounts: accounts)
        let sender = ShareSender(messenger: messenger, attachments: ServerAttachments(accounts: accounts), store: store)
        let result = await sender.send(note, files: ready, preview: preview, to: targets)
        // The copies for this person's other devices go before the sheet closes.
        await messenger.flushSync()
        chosen.removeAll { result.handled.contains($0) }

        if result.uploadFailed {
            problem = "Couldn't send the file. Check your connection and try again."
            stage = .choosing
            return
        }
        ShareHandoff.finish(share)
        LogStore.shared.flush()
        if result.someNotSent { stage = .notice("Not everything was sent. Open WireDog Messenger to try again.") }
        else { close() }
    }

    private func prepare(_ item: PendingShare.Item, in share: PendingShare) async -> PickedFile? {
        let url = ShareHandoff.fileURL(item, in: share)
        var file: PickedFile?
        switch item.kind {
        case .image:
            // A share window has little memory: a large photo is read at the size it will be sent, not full size.
            file = Self.image(at: url, longestSide: SendQuality.current.startingSide).flatMap { MediaPrep.photo(from: $0) }
                ?? MediaPrep.file(at: url)
        case .video: file = await MediaPrep.video(at: url)
        case .file, .text: file = MediaPrep.file(at: url)
        }
        // The copy here has a made-up name: a file keeps the name the person knows it by.
        if file?.description.fileName != nil { file?.description.fileName = Clean.fileName(item.name) }
        return file
    }

    private static func image(at url: URL, longestSide: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: longestSide]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    // MARK: What was shared

    private func copy(_ providers: [NSItemProvider]) async -> Bool {
        guard var share = try? ShareHandoff.begin() else { return false }
        for provider in providers {
            if let item = await copy(provider, into: share) { share.items.append(item) }
        }
        self.share = share
        // Smaller when there are many, so the share window does not run out of memory.
        let side: CGFloat = share.items.count > 4 ? 500 : 900
        for item in share.items where item.kind == .image || item.kind == .video {
            let url = ShareHandoff.fileURL(item, in: share)
            stills[item.file] = item.kind == .image ? Self.image(at: url, longestSide: side) : await MediaPrep.still(of: AVURLAsset(url: url))
        }
        return !share.items.isEmpty
    }

    private func copy(_ provider: NSItemProvider, into share: PendingShare) async -> PendingShare.Item? {
        let folder = ShareHandoff.folder(of: share)
        // A picture, a video or a file arrives as a file to copy.
        for (type, kind) in [(UTType.image, PendingShare.Item.Kind.image), (.movie, .video), (.data, .file)]
        where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let copied: PendingShare.Item? = await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    guard let url else { return continuation.resume(returning: nil) }
                    let name = UUID().uuidString + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
                    do {
                        try FileManager.default.copyItem(at: url, to: folder.appending(path: name))
                        continuation.resume(returning: PendingShare.Item(kind: kind, file: name, name: url.lastPathComponent))
                    } catch {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let copied { return copied }
        }
        // A web address, or text.
        for type in [UTType.url, .plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let loaded = try? await provider.loadItem(forTypeIdentifier: type.identifier)
            let text = (loaded as? URL)?.absoluteString ?? (loaded as? String) ?? ""
            if !text.isEmpty { return PendingShare.Item(kind: .text, file: "", name: text) }
        }
        return nil
    }
}
