// ChatInfoReactionRow.swift

import SwiftUI
@preconcurrency import TDLibKit

/// A reaction on the Reactions screens: a standard emoji with Telegram's name for it, or a custom
/// emoji's picture and the emoji it stands for.
struct ChatInfoReactionRow: View {
    let reaction: TelegramReactionSettings.Reaction
    let store: TelegramCustomEmojiReactions
    let service: any TelegramService

    var body: some View {
        switch reaction {
        case .emoji(let emoji):
            if let title = store.emojiTitles[emoji] {
                Text(verbatim: "\(emoji) \(title)")
            } else {
                Text(verbatim: emoji)
            }
        case .custom(let id):
            if let sticker = store.pickedStickers[id] {
                ChatInfoCustomEmojiRow(sticker: sticker, service: service)
            } else {
                ProgressView()
            }
        }
    }
}
