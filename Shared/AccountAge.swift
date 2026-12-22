import Foundation

/// Others only ever see an age range, never a creation date.
enum AccountAge: String, CaseIterable, Codable {
    case new, underAMonth, underAYear, overAYear
    /// Not known yet, for example for someone who has just written to you.
    case unknown

    var longLabel: String {
        switch self {
        case .new: return "New account, under a week"
        case .underAMonth: return "Under a month old"
        case .underAYear: return "Under a year old"
        case .overAYear: return "Over a year old"
        case .unknown: return "Account age not shown yet"
        }
    }

    var shortLabel: String {
        switch self {
        case .new: return "New, under a week"
        case .underAMonth: return "Under a month"
        case .underAYear: return "Under a year"
        case .overAYear: return "Over a year"
        case .unknown: return "Age not shown"
        }
    }

    /// Recent accounts are where spam and scams come from.
    var needsCare: Bool { self == .new || self == .underAMonth || self == .unknown }

    /// The server's range. Anything unexpected is treated as new.
    init(serverValue: String?) {
        switch serverValue {
        case "under_month": self = .underAMonth
        case "under_year": self = .underAYear
        case "over_year": self = .overAYear
        default: self = .new
        }
    }
}
