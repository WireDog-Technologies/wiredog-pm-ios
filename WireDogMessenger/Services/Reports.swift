import Foundation

enum ReportReason: String, CaseIterable, Identifiable, Codable {
    case spam, scam, harassment, illegal, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spam: return "Spam"
        case .scam: return "Scam or fraud"
        case .harassment: return "Harassment or threats"
        case .illegal: return "Illegal content"
        case .other: return "Something else"
        }
    }
}

/// A report is the reporter's own choice: the account, why, and only the messages they agree to send.
struct Report: Equatable {
    var accountID: String
    var reason: ReportReason
    var note: String
    var messages: [String]
}

protocol ReportService {
    func send(_ report: Report) async throws
}

/// For previews and tests: nothing leaves the phone. It keeps what it was given.
final class LocalReports: ReportService {
    private(set) var sent: [Report] = []
    var failure: Error?

    func send(_ report: Report) async throws {
        if let failure { throw failure }
        sent.append(report)
    }
}

struct ServerReports: ReportService {
    let accounts: ServerAccounts

    func send(_ report: Report) async throws {
        guard let account = try accounts.savedAccount(), account.accountID != nil else { throw AccountError.noAccount }
        struct Body: Encodable {
            var accountId: String
            var reason: String
            var note: String
            var messages: [String]
        }
        // The server refuses an empty message (a photo with no caption has no text), a long one, and a long note, so
        // the report is made to fit rather than failing over something the person can't see.
        let messages = report.messages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { String($0.prefix(4_000)) }
        let body = try JSONEncoder().encode(Body(accountId: report.accountID, reason: report.reason.rawValue,
                                                 note: String(report.note.prefix(500)), messages: Array(messages.suffix(10))))
        _ = try await accounts.send("POST", "v1/reports", body: body, as: account)
        AppLog.info("chat", "Report sent")
    }
}
