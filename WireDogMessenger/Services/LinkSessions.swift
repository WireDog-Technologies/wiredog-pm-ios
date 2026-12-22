import Foundation
import Observation
import UIKit

/// What kind of device this is, for the name the account shows in its device list.
enum ThisDevice {
    static var kind: LinkedDevice.Kind {
        if ProcessInfo.processInfo.isiOSAppOnMac { return .mac }
        return UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
    }

    /// What this device is called. An iPad app on a Mac is told its name is just "iPad", so a Mac uses its own name.
    static var name: String {
        if ProcessInfo.processInfo.isiOSAppOnMac {
            var host = ProcessInfo.processInfo.hostName
            if host.hasSuffix(".local") { host = String(host.dropLast(6)) }
            host = host.replacingOccurrences(of: "-", with: " ")
            return host.isEmpty ? "Mac" : String(host.prefix(40))
        }
        return String(UIDevice.current.name.prefix(40))
    }
}

/// The new device's side of linking: shows a code, receives the account from a device that already has it, and joins.
/// The account crosses the local network over the same encrypted link used to move to a new phone, and the new device
/// makes keys of its own. Nothing about the account reaches the server except those new public keys.
@MainActor @Observable
final class IncomingLink {
    enum Stage: Equatable {
        case starting
        case waiting(code: String)
        case receiving(Double)
        case joining
        case done
        case failed(String)
    }

    private(set) var stage: Stage = .starting
    private var listener: TransferListener?
    private var link: SecureTransferLink?
    private var task: Task<Void, Never>?
    func start(model: AppModel, name: String = ThisDevice.name, kind: LinkedDevice.Kind = ThisDevice.kind) {
        guard task == nil else { return }
        task = Task { await run(model, name: name, kind: kind) }
    }

    func cancel() {
        task?.cancel()
        task = nil
        listener?.stop()
        link?.close()
        if stage != .done { stage = .starting }
    }

    private func run(_ model: AppModel, name: String, kind: LinkedDevice.Kind) async {
        do {
            guard await LocalNetwork.check() else { throw TransferError.notOnWiFi }
            let listener = TransferListener()
            self.listener = listener
            let invite = try await listener.start(purpose: .link, deviceName: name, deviceKind: ServerDeviceRegistry.kindText(kind))
            stage = .waiting(code: invite.code)
            let link = try await listener.accept()
            self.link = link
            listener.stop()

            stage = .receiving(0)
            let data = try await link.receive(limit: TransferBundle.largest) { [weak self] fraction in
                Task { @MainActor in self?.stage = .receiving(fraction) }
            }
            stage = .joining
            do {
                let bundle = try JSONDecoder().decode(TransferBundle.self, from: data)
                try await model.adoptLinkBundle(bundle, deviceName: name, kind: kind)
            } catch {
                try? await link.send(try JSONEncoder().encode(TransferReply(status: .failed, reason: error.localizedDescription)))
                throw error
            }
            try await link.send(try JSONEncoder().encode(TransferReply(status: .imported, reason: nil)))
            // Closing the moment the answer is sent can cut the answer off before the other device has read it.
            try? await Task.sleep(for: .seconds(2))
            link.close()
            stage = .done
        } catch is CancellationError {
            // Cancelled by the person.
        } catch {
            stage = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

/// The phone's side of linking: scans the new device's code, and once the person has approved it, sends what the device
/// needs. The phone keeps the account and carries on as before.
@MainActor @Observable
final class OutgoingLink {
    enum Stage: Equatable {
        case ready
        case connecting
        case sending(Double)
        case finishing
        case done
        case failed(String)
    }

    private(set) var stage: Stage = .ready
    /// Connecting is taking a while: the screen then says what usually helps.
    private(set) var slow = false

    /// What the scanned code says about the device wanting to join. Nil for anything that isn't a link code.
    static func invite(from code: String) -> TransferInvite? {
        guard let invite = TransferInvite(code: code), invite.purpose == .link else { return nil }
        return invite
    }

    /// Returns true when the new device has joined.
    @discardableResult
    func send(code: String, model: AppModel) async -> Bool {
        guard let invite = Self.invite(from: code) else {
            stage = .failed("That isn't a code from a device that wants to join.")
            return false
        }
        // Before anything is asked of the server: without Wi-Fi it cannot work, and a permission would be wasted.
        guard await LocalNetwork.check() else {
            stage = .failed(TransferError.notOnWiFi.errorDescription ?? "")
            return false
        }
        stage = .connecting
        slow = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if self?.stage == .connecting { self?.slow = true }
        }
        // The devices on the account before, so that a lost answer can be settled by looking at the account itself.
        let before = Set(((try? await model.deviceRegistry.list()) ?? []).compactMap(\.number))
        var sentAll = false
        do {
            let bundle = try await model.makeLinkBundle()
            let data = try JSONEncoder().encode(bundle)
            let link = try await TransferConnector.connect(invite)
            defer { link.close() }
            stage = .sending(0)
            try await link.send(data) { [weak self] fraction in
                Task { @MainActor in self?.stage = .sending(fraction) }
            }
            sentAll = true
            stage = .finishing
            let answer = try await link.receive(limit: 4_096)
            let reply = try JSONDecoder().decode(TransferReply.self, from: answer)
            guard reply.status == .imported else { throw TransferError.refused(reply.reason ?? "The new device couldn't join.") }
            await model.loadDevices()
            stage = .done
            return true
        } catch {
            // Everything was sent, and the connection ended before the answer arrived. If the account now has a device it did
            // not have before, the new device joined, and that is the answer.
            if sentAll, let after = try? await model.deviceRegistry.list(), after.contains(where: { $0.number.map { !before.contains($0) } ?? false }) {
                AppLog.info("devices", "The answer was lost, but the new device joined")
                await model.loadDevices()
                stage = .done
                return true
            }
            stage = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return false
        }
    }
}
