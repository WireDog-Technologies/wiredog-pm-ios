import Observation
import SwiftUI

enum Route: Hashable {
    case chat(Chat.ID)
    case chatInfo(Chat.ID)
    case safetyNumber(Chat.ID)
    /// The safety number screen opened from the line about an unfinished check.
    case keyCheck(Chat.ID)
    /// The number for a group member there is no chat with.
    case memberSafetyNumber(Chat.ID, String)
    case messageInfo(Chat.ID, Message.ID)
    case chatMedia(Chat.ID)
    case groupInfo(Chat.ID)
    case newGroup
    case enterHandle
    case addHandle(String)
    case sentRequest(String)
    case timer(TimerTarget)
    case requests
    case request(MessageRequest.ID)
    case profile
    case account
    case accountData
    case privacy
    case devices
    case recoveryKey
    case backups
    case appearance
    case appIcon
    case chatColor
    case recipientChatColor
    case wallpaper
    case notificationSettings
    case notificationShow
    case notificationMuted
    case help
    case faq
    case contactUs
    case supportChat
    case debugLog
    case moreFromWireDog
    case blocked
    case appLock
    case licenses
}

/// One path for both layouts: the whole screen on iPhone, the right column on iPad and Mac.
@MainActor
@Observable
final class Router {
    var path: [Route] = []
    var tab: MainTab = .chats
    var isSplit = false

    /// Opened from a list: replaces the right column on iPad and Mac.
    func show(_ route: Route) {
        if isSplit {
            path = [route]
        } else {
            path.append(route)
        }
    }

    /// Opened from the screen being viewed.
    func push(_ route: Route) { path.append(route) }

    func pop() {
        if !path.isEmpty { path.removeLast() }
    }

    func popToRoot() { path = [] }

    func replaceTop(with route: Route) {
        pop()
        path.append(route)
    }

    /// In two columns the first screen on the right has nowhere to go back to.
    var canGoBack: Bool { path.count > (isSplit ? 1 : 0) }

    var backAction: (() -> Void)? {
        canGoBack ? { [weak self] in self?.pop() } : nil
    }
}
