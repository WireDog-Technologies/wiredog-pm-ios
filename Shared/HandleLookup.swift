import Foundation

/// What a handle lookup found.
struct HandleLookup: Equatable {
    var name: String
    var tone: AvatarTone
    var age: AccountAge
    /// The account behind the handle, once it is known.
    var accountID: String? = nil
}
