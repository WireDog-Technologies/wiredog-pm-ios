import Foundation
import Observation

/// The new phone's side: shows a code, receives the account, holds it until the old phone has let go.
@MainActor @Observable
final class IncomingTransfer {
    enum Stage: Equatable {
        case starting
        case waiting(code: String)
        case receiving(Double)
        /// Everything is saved here and the old phone has been told. This phone does not use the account yet.
        case holding
        case done
        case failed(String)
    }

    private(set) var stage: Stage = .starting
    private var listener: TransferListener?
    private var link: SecureTransferLink?
    private var task: Task<Void, Never>?
    func start(model: AppModel) {
        guard task == nil else { return }
        task = Task { await run(model) }
    }

    /// The app was closed after everything was saved but before the old phone confirmed: carry on from there.
    func resumeHolding() { stage = .holding }

    func cancel() {
        task?.cancel()
        task = nil
        listener?.stop()
        link?.close()
        if case .holding = stage { return }
        if case .done = stage { return }
        stage = .starting
    }

    private func run(_ model: AppModel) async {
        do {
            guard await LocalNetwork.check() else { throw TransferError.notOnWiFi }
            let listener = TransferListener()
            self.listener = listener
            let invite = try await listener.start()
            stage = .waiting(code: invite.code)
            let link = try await listener.accept()
            self.link = link
            listener.stop()

            stage = .receiving(0)
            let data = try await link.receive(limit: TransferBundle.largest) { [weak self] fraction in
                Task { @MainActor in self?.stage = .receiving(fraction) }
            }
            let bundle: TransferBundle
            do { bundle = try JSONDecoder().decode(TransferBundle.self, from: data) }
            catch {
                try? await Self.reply(.init(status: .failed, reason: "It didn't arrive in a form this device understands."), on: link)
                throw TransferError.unsupported
            }
            do { try model.stageTransferBundle(bundle) }
            catch {
                // Whatever was written is taken back out: nothing was moved.
                model.discardStagedTransfer()
                try? await Self.reply(.init(status: .failed, reason: error.localizedDescription), on: link)
                throw error
            }
            // Saved here. From now on this phone holds a copy it must not use until the old phone says it let go.
            model.markTransferStaged(true)
            stage = .holding
            try await Self.reply(.init(status: .imported, reason: nil), on: link)

            // The old phone erases itself, then tells us. If that message is lost the person can continue by hand.
            let final = try await link.receive(limit: 4_096)
            if let reply = try? JSONDecoder().decode(TransferReply.self, from: final), reply.status == .wiped {
                finish(model)
            }
        } catch is CancellationError {
            // Cancelled by the person.
        } catch {
            // If everything was already saved, keep holding: the old phone may have let go and the message was lost.
            if case .holding = stage { return }
            stage = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private static func reply(_ reply: TransferReply, on link: SecureTransferLink) async throws {
        try await link.send(try JSONEncoder().encode(reply))
    }

    /// The person says the old phone shows that it moved.
    func finish(_ model: AppModel) {
        guard stage == .holding else { return }
        model.markTransferStaged(false)
        model.activateTransferredAccount()
        stage = .done
        link?.close()
    }

    /// The old phone did not let go, so what this phone holds is thrown away.
    func startOver(_ model: AppModel) {
        task?.cancel()
        task = nil
        link?.close()
        model.discardStagedTransfer()
        stage = .starting
    }
}

/// The old phone's side: scans the code, sends the account, and lets go once the new phone confirms.
@MainActor @Observable
final class OutgoingTransfer {
    enum Stage: Equatable {
        case ready
        case connecting
        case sending(Double)
        case finishing
        case done
        case failed(String)
    }

    private(set) var stage: Stage = .ready

    /// Returns true when the account has moved and this phone has let go.
    @discardableResult
    func send(code: String, model: AppModel) async -> Bool {
        guard let invite = TransferInvite(code: code), invite.purpose == .move else {
            stage = .failed("That isn't a code from the new device.")
            return false
        }
        guard await LocalNetwork.check() else {
            stage = .failed(TransferError.notOnWiFi.errorDescription ?? "")
            return false
        }
        stage = .connecting
        // From here this phone neither collects nor sends, so the new phone can carry on from exactly this point.
        model.transferInProgress = true
        do {
            let bundle = try model.makeTransferBundle()
            let data = try JSONEncoder().encode(bundle)
            let link = try await TransferConnector.connect(invite)
            defer { link.close() }
            stage = .sending(0)
            try await link.send(data) { [weak self] fraction in
                Task { @MainActor in self?.stage = .sending(fraction) }
            }
            stage = .finishing
            let answer = try await link.receive(limit: 4_096)
            let reply = try JSONDecoder().decode(TransferReply.self, from: answer)
            guard reply.status == .imported else {
                throw TransferError.refused(reply.reason ?? "The new device couldn't save it.")
            }
            // The new phone holds everything. Let go, then say so.
            model.finishMovingAway()
            try? await link.send(try JSONEncoder().encode(TransferReply(status: .wiped, reason: nil)))
            stage = .done
            return true
        } catch {
            model.transferInProgress = false
            stage = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return false
        }
    }
}
