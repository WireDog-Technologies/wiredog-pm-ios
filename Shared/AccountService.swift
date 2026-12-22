import Foundation

enum AccountError: LocalizedError, Equatable {
    case handleTaken
    case notFound
    case noAccount
    case ownHandle
    case emptyMessage
    case messageTooLong
    /// Apple's proof of a genuine app was refused, or couldn't be made right now.
    case attestationFailed
    /// A ban marked this device, so it can't make an account.
    case deviceBanned
    /// This device can't make that proof.
    case deviceNotSupported
    /// The server can't vouch for who is sending, and nothing is sent without that.
    case cannotSendSecurely
    /// The key shown for someone is not the one in the public key list.
    case transparencyFailure
    case invalidKey
    case safetyNumberChanged
    case noAccountForKey
    case restoreRefused
    /// The words are no longer the account's: new ones were made.
    case wordsReplaced
    /// Another device is making new words right now.
    case wordsPending
    /// Sign-in was refused and the server did not say why. Nothing on this device may be erased for it.
    case unauthorized
    /// The server says this device's sign-in was ended on purpose: removed, replaced by a restore, or the account deleted.
    case signedOut
    /// The server says to wait. It tells us how many seconds, when it knows.
    case rateLimited(retryAfter: Int?)
    case server(Int)
    case unreachable
    case keychain(OSStatus)

    /// "30 seconds", "2 minutes", "1 hour": rounded up, so it is never too early.
    static func waitText(_ seconds: Int) -> String {
        func plural(_ count: Int, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s")" }
        if seconds < 60 { return plural(max(seconds, 1), "second") }
        if seconds < 3_600 { return plural((seconds + 59) / 60, "minute") }
        return plural((seconds + 3_599) / 3_600, "hour")
    }

    var errorDescription: String? {
        switch self {
        case .handleTaken: return "That handle is taken. Try again."
        case .notFound: return "Not found."
        case .noAccount: return "Finish setting up your account first."
        case .ownHandle: return "That's your own handle."
        case .emptyMessage: return "Write a message first."
        case .attestationFailed: return "We couldn't confirm this is a genuine copy of WireDog Private Messenger. Check your connection and try again."
        case .cannotSendSecurely: return "Messages can't be sent securely right now. Try again in a little while."
        case .transparencyFailure: return "This person's key doesn't match the public key list, so nothing was sent. Their account may have been tampered with."
        case .deviceBanned: return "This device can't create a WireDog account."
        case .deviceNotSupported: return "This device can't prove it is genuine, so an account can't be made on it. Use an iPhone or iPad."
        case .messageTooLong: return "That message is too long. A message can be about 2,000 characters."
        case .wordsReplaced: return "This Recovery Key was replaced. Open WireDog on the device where you created the new one."
        case .wordsPending: return "A new Recovery Key is being created on another device. Try again in a few minutes."
        case .safetyNumberChanged: return "Their safety number didn't match what this device has. Check it in Chat info."
        case .invalidKey: return "Those words aren't a valid Recovery Key. Check each one for a typo."
        case .noAccountForKey: return "No account found for this Recovery Key."
        case .restoreRefused: return "This Recovery Key can no longer restore that account."
        case .rateLimited(let wait):
            guard let wait else { return "Too many tries. Wait a while and try again." }
            return "Too many tries. Try again in \(Self.waitText(wait))."
        case .unreachable: return "Can't reach the server. Check your connection and try again."
        case .unauthorized, .signedOut, .server: return "The server couldn't do that. Try again later."
        case .keychain: return "This device couldn't store your keys."
        }
    }
}

/// This phone's account on the server.
protocol AccountService {
    /// Creates the account if this phone has none, then makes `handle` its handle.
    func claim(handle: String) async throws
    /// Removes the account from the server and its keys from this phone.
    func deleteAccount() async throws
    /// Shows the server this account's own handle, so a stored fingerprint made with an older server secret can be moved to the
    /// current one. Changes nothing the person can see. Best effort.
    func refreshHandle(_ handle: String) async
    /// The account this device holds a sign-in for, if any.
    var accountID: String? { get }
    /// Asks the server whether it still accepts this device. Throws `unauthorized` or `signedOut` when it does not.
    func checkSignIn() async throws
    /// Removes this device's sign-in and keys. The server is not asked and nothing on it changes.
    func forget()
    /// Deletes the account and, in the same step, its recovery records.
    func deleteAccount(removing records: [RecoveryReference]) async throws
}

/// What lets the server remove a recovery record: its ID and the secret that may change it.
struct RecoveryReference: Encodable {
    var recordID: Data
    var auth: Data

    enum CodingKeys: String, CodingKey { case recordID = "recordId", auth }
}

extension AccountService {
    func deleteAccount(removing records: [RecoveryReference]) async throws { try await deleteAccount() }
    func refreshHandle(_ handle: String) async {}
    var accountID: String? { nil }
    func checkSignIn() async throws {}
    func forget() {}
}

/// For previews and tests: nothing leaves the device.
struct LocalAccounts: AccountService {
    func claim(handle: String) async throws {}
    func deleteAccount() async throws {}
}

struct ServerAccounts: AccountService {
    let baseURL: URL
    var store: SecretStore = KeychainStore()
    var session = URLSession(configuration: .ephemeral)
    /// Proves the app is genuine when the server asks, before an account is made.
    var attester: DeviceAttester = AppAttester()
    /// Apple's DeviceCheck token for signup. The app sets the real one; tests and the extension have none.
    var deviceTokens: DeviceTokenSource = NoDeviceTokens()

    /// A refusal is passed on. Whether the saved account may be replaced is for the caller to decide.
    func claim(handle: String) async throws {
        try await claim(handle, as: registeredAccount())
    }

    var accountID: String? { (try? savedAccount())?.accountID }

    func checkSignIn() async throws {
        guard let account = try savedAccount(), account.accountID != nil else { return }
        _ = try await send("GET", "v1/account/status", body: nil, as: account)
    }

    func forget() { try? store.delete() }

    func refreshHandle(_ handle: String) async {
        guard let account = try? savedAccount(), account.accountID != nil,
              let body = try? JSONSerialization.data(withJSONObject: ["handle": handle]) else { return }
        _ = try? await send("POST", "v1/handle/refresh", body: body, as: account)
    }

    func deleteAccount() async throws { try await deleteAccount(removing: []) }

    func deleteAccount(removing records: [RecoveryReference]) async throws {
        guard let account = try savedAccount(), account.accountID != nil else {
            try store.delete()
            return
        }
        do {
            _ = try await send("DELETE", "v1/account", body: records.isEmpty ? nil : try JSONEncoder().encode(["records": records]), as: account)
        } catch AccountError.signedOut {
            // Already gone. A plain refusal is not proof of that, so it is passed on.
        }
        try store.delete()
        AppLog.info("account", "Account deleted")
    }

    /// Asks the server who has this handle. Nil when no one does.
    func lookUp(handle: String) async throws -> HandleLookup? {
        guard let account = try savedAccount(), account.accountID != nil else { throw AccountError.noAccount }
        struct Found: Decodable {
            let accountId: String
            let age: String?
        }
        do {
            let data = try await send("POST", "v1/handle/lookup",
                                      body: JSONEncoder().encode(["handle": handle]), as: account)
            let found = try JSONDecoder().decode(Found.self, from: data)
            return HandleLookup(name: Handle.displayName(from: handle), tone: Handle.tone(for: handle),
                                age: AccountAge(serverValue: found.age), accountID: found.accountId)
        } catch AccountError.notFound {
            return nil
        }
    }

    private func claim(_ handle: String, as account: DeviceAccount) async throws {
        _ = try await send("PUT", "v1/handle", body: JSONEncoder().encode(["handle": handle]), as: account)
        AppLog.info("account", "Handle registered")
    }

    func savedAccount() throws -> DeviceAccount? {
        try store.load().map { try JSONDecoder().decode(DeviceAccount.self, from: $0) }
    }

    private func registeredAccount() async throws -> DeviceAccount {
        var account: DeviceAccount
        if let saved = try savedAccount() {
            account = saved
        } else {
            account = try DeviceAccount.generate()
            // Keys are saved before the server learns of them, so they can't be lost.
            try store.save(JSONEncoder().encode(account))
        }
        guard account.accountID == nil else { return account }

        struct Created: Decodable { let accountId: String }
        let proof = try await attestationIfAsked()
        let device = await deviceTokens.token()
        let (status, data) = try await request("POST", "v1/accounts",
                                               body: JSONEncoder().encode(SignupBody(registration: account.registration, attestation: proof, device: device)),
                                               as: nil)
        if status == 403 {
            struct Refused: Decodable { var error: String? }
            if (try? JSONDecoder().decode(Refused.self, from: data))?.error == "device_banned" { throw AccountError.deviceBanned }
            // Apple's proof was checked and refused.
            if proof != nil { throw AccountError.attestationFailed }
        }
        guard (200..<300).contains(status) else { throw error(for: status, data) }
        account.accountID = try JSONDecoder().decode(Created.self, from: data).accountId
        try store.save(JSONEncoder().encode(account))
        AppLog.info("account", "Account created")
        return account
    }

    /// Asks whether the server wants proof of a genuine app, and if so makes it, for the challenge it gave.
    /// An older server that has no such question gets none.
    private func attestationIfAsked() async throws -> AttestationProof? {
        let (status, data) = try await request("GET", "v1/attest/challenge", body: nil, as: nil)
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw error(for: status, data) }
        struct Asked: Decodable {
            var required: Bool
            var challenge: Data?
        }
        let asked = try JSONDecoder().decode(Asked.self, from: data)
        guard asked.required else { return nil }
        guard let challenge = asked.challenge else { throw AccountError.attestationFailed }
        return try await attester.prove(challenge: challenge)
    }

    /// A call whose answer the caller reads itself, whatever the status.
    func request(_ method: String, _ path: String, body: Data?,
                 as account: DeviceAccount?, headers: [String: String] = [:]) async throws -> (status: Int, data: Data) {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        // A sleeping server can take a while to answer.
        request.timeoutInterval = 60
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let account, let id = account.accountID {
            let credentials = "\(id).\(account.device):\(account.registration.deviceSecret.base64EncodedString())"
            request.setValue("Basic " + Data(credentials.utf8).base64EncodedString(),
                             forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if (error as NSError).code == NSURLErrorCancelled { throw CancellationError() }
            AppLog.error("server", "\(method) /\(path) failed, code \((error as NSError).code)")
            throw AccountError.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 {
            // "Slow down", with how long to wait.
            let wait = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }
            AppLog.error("server", "\(method) /\(path) HTTP 429")
            throw AccountError.rateLimited(retryAfter: wait)
        }
        if (200..<300).contains(status) {
            // The inbox is checked every few seconds.
            if path != "v1/messages" || method != "GET" { AppLog.info("server", "\(method) /\(path) HTTP \(status)") }
        } else {
            AppLog.error("server", "\(method) /\(path) HTTP \(status)")
        }
        return (status, data)
    }

    /// The signed-in request that opens the live connection.
    func socketRequest(for account: DeviceAccount) -> URLRequest? {
        guard let id = account.accountID,
              var parts = URLComponents(url: baseURL.appending(path: "v1/socket"), resolvingAgainstBaseURL: false)
        else { return nil }
        parts.scheme = baseURL.scheme == "http" ? "ws" : "wss"
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url)
        let credentials = "\(id).\(account.device):\(account.registration.deviceSecret.base64EncodedString())"
        request.setValue("Basic " + Data(credentials.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        return request
    }

    /// Only a clear "signed_out" from the server counts as that. Anything unclear is a plain refusal.
    func error(for status: Int, _ data: Data = Data()) -> AccountError {
        struct Refused: Decodable { var error: String? }
        switch status {
        case 401: return (try? JSONDecoder().decode(Refused.self, from: data))?.error == "signed_out" ? .signedOut : .unauthorized
        case 404: return .notFound
        case 403 where (try? JSONDecoder().decode(Refused.self, from: data))?.error == "words_replaced": return .wordsReplaced
        case 409:
            switch (try? JSONDecoder().decode(Refused.self, from: data))?.error {
            case "words_replaced": return .wordsReplaced
            case "words_pending": return .wordsPending
            default: return .handleTaken
            }
        case 429: return .rateLimited(retryAfter: nil)
        default: return .server(status)
        }
    }

    func send(_ method: String, _ path: String, body: Data?, as account: DeviceAccount?) async throws -> Data {
        let (status, data) = try await request(method, path, body: body, as: account)
        guard (200..<300).contains(status) else { throw error(for: status, data) }
        return data
    }
}
