import UserNotifications

/// Turns the generic push into a real alert. The push says only "You have a new message"; this runs on the phone for
/// a few seconds, reads the waiting message, decrypts it and looks up who it is from. Apple and the server never
/// see any of that. If anything goes wrong or time runs out, the generic alert is shown as it came.
final class NotificationService: UNNotificationServiceExtension {
    private var handler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var work: Task<Void, Never>?
    private var delivered = false

    /// iOS gives about 30 seconds. Stop well before it.
    private let budget: Duration = .seconds(20)

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        handler = contentHandler
        content = request.content.mutableCopy() as? UNMutableNotificationContent
        // The server's own wording may be older than this app's. Whatever happens next, the generic alert carries this title.
        if content?.title == "WireDog PM" { content?.title = "WireDog Messenger" }
        work = Task { @MainActor in
            AppGroup.migrate()
            await process()
            finish()
        }
    }

    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        finish()
    }

    private func finish() {
        guard !delivered, let handler, let content else { return }
        delivered = true
        LogStore.shared.flush()
        handler(content)
    }

    /// Reads what is waiting, puts the real text in the alert, then tells the senders it arrived. The alert is
    /// filled in first, so if time runs out while the receipts go, the right text is still what shows.
    @MainActor
    private func process() async {
        guard let base = ServerConfig.apiBaseURL else { return }
        // While the account is moving to another phone, nothing here may collect: the other phone is about to carry
        // on from exactly this point, and the alert stays the generic one.
        if AppGroup.defaults.bool(forKey: AppGroup.transferKey) { return }
        let messenger = ServerMessenger(accounts: ServerAccounts(baseURL: base))
        let preview = NotificationPreview.current
        let budget = self.budget

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                // Plain alerts still read the message, so the sender sees "delivered"; they just don't show it.
                guard let items = try? await messenger.collect() else {
                    AppLog.error("notify", "A push came but what was waiting couldn't be read")
                    return
                }
                let directory = NotificationDirectoryStore().load()
                let made = NotificationContent.make(for: items, directory: directory, preview: preview)
                // What was decided, with counts only: no names, no text.
                AppLog.info("notify", "Push: \(items.count) waiting, alert \(made.map { $0.quiet ? "quiet" : "with text" } ?? "generic"), shows \(preview.rawValue), \(directory.known.count) known, \((directory.muted ?? []).count) muted, \(directory.blocked.count) blocked")
                // The number on the app's icon goes up by what this push brought, so it is right while the app is closed.
                let added = NotificationContent.newUnread(for: items, directory: directory)
                if added > 0 {
                    let total = max(0, AppGroup.defaults.integer(forKey: AppGroup.badgeKey)) + added
                    AppGroup.defaults.set(total, forKey: AppGroup.badgeKey)
                    self.content?.badge = NSNumber(value: total)
                }
                // Stays on this phone: lets the app hold back the banner for the chat that is already open.
                if let thread = NotificationContent.thread(for: items) { self.content?.threadIdentifier = thread }
                if let text = made {
                    self.content?.title = text.title
                    self.content?.body = text.body
                    if text.quiet {
                        // Muted: it arrives in the list without a sound, and doesn't wake the screen.
                        self.content?.sound = nil
                        self.content?.interruptionLevel = .passive
                    }
                }
                // Only blocked people wrote. iOS does not let an app hide an alert completely without a permission from Apple,
                // so it stays in the list as one line, with no sound and no light.
                if !items.isEmpty, items.allSatisfy({ directory.blocked.contains($0.from) }) {
                    self.content?.sound = nil
                    self.content?.interruptionLevel = .passive
                }
                // Nothing new: the app already read these, so an app in front doesn't show a second, generic alert.
                if items.isEmpty { self.content?.userInfo["wdNothingNew"] = true }
                let receipted = ReceiptedStore()
                for delivery in NotificationContent.deliveries(for: items, directory: directory) {
                    do {
                        try await messenger.send(Payload(kind: .delivered, ids: delivery.ids), to: delivery.sender)
                        // The app skips these when it opens, so the sender gets one notice, not two.
                        receipted.add(delivery.ids)
                    } catch {
                        // Counts only. The app sends it when it opens.
                        AppLog.error("notify", "A delivered notice for \(delivery.ids.count) message(s) couldn't be sent: \(type(of: error))")
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: budget)
            }
            await group.next()
            group.cancelAll()
        }
    }
}
