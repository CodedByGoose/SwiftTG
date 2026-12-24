// ChatInfoRecentActionsOpenedInviteLink.swift

import Foundation

/// An invite link opened from Recent Actions, with its creator's links loaded so its screen can
/// show it.
struct ChatInfoRecentActionsOpenedInviteLink: Identifiable, Hashable {
    let link: String
    let store: TelegramInviteLinksStore

    var id: String { link }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.link == rhs.link && lhs.store === rhs.store
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(link)
    }
}
