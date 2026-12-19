// TelegramCustomEmojiReactions.swift

import Foundation
import Observation
@preconcurrency import TDLibKit

// MARK: - TelegramCustomEmojiReactions

/// The reactions a channel can add: Telegram's name for each standard emoji, the user's emoji
/// packs, the picked custom emoji, search, and the channel's boost level, which caps how many
/// custom emoji can be saved, as in Telegram.
@MainActor @Observable final class TelegramCustomEmojiReactions {
    // MARK: Lifecycle

    init(chatId: Int64, service: any TelegramService) {
        self.chatId = chatId
        self.service = service
    }

    // MARK: Internal

    /// Nil until Telegram says; a channel at level 0 can't add custom emoji.
    private(set) var boostLevel: Int?
    /// The installed emoji packs, nil until loaded.
    private(set) var packs: [StickerSetInfo]?
    private(set) var packStickers = [TdInt64: [Sticker]]()
    /// The picked custom emoji, by id, to show them.
    private(set) var pickedStickers = [TdInt64: Sticker]()
    /// Telegram's name for each standard emoji, shown next to it.
    private(set) var emojiTitles = [String: String]()

    static func customEmojiId(_ sticker: Sticker) -> TdInt64? {
        if case .stickerFullTypeCustomEmoji(let value) = sticker.fullType {
            value.customEmojiId
        } else {
            nil
        }
    }

    func loadBoostLevel() async {
        boostLevel = try? await service.getChatBoostStatus(chatId: chatId).level
    }

    func loadPacks() async {
        guard packs == nil else { return }
        packs = await (try? service.getInstalledStickerSets(stickerType: .stickerTypeCustomEmoji))?.sets ?? []
    }

    func loadPack(_ id: TdInt64) async {
        guard packStickers[id] == nil,
              let set = try? await service.getStickerSet(setId: id) else { return }
        packStickers[id] = set.stickers
        for sticker in set.stickers {
            if let id = Self.customEmojiId(sticker) {
                pickedStickers[id] = pickedStickers[id] ?? sticker
            }
        }
    }

    func loadTitles(_ emojis: [String]) async {
        for emoji in emojis where emojiTitles[emoji] == nil {
            guard let reaction = try? await service.getEmojiReaction(emoji: emoji) else { continue }
            guard !Task.isCancelled else { return }
            emojiTitles[emoji] = reaction.title
        }
    }

    /// Searches like Telegram's emoji keyboard: the words become emoji, which find standard
    /// reactions and custom emoji in the user's packs and in Telegram's catalogue.
    func search(_ query: String, among emojis: [String]) async -> (emojis: [String], stickers: [Sticker]) {
        let keywords = await (try? service.searchEmojis(inputLanguageCodes: nil, text: query))?
            .emojiKeywords
            .map(\.emoji) ?? []
        let matchingEmojis = emojis.filter { emoji in
            keywords.contains(emoji) || emoji == query
                || emojiTitles[emoji]?.localizedCaseInsensitiveContains(query) == true
        }
        async let installed = try? service.getStickers(
            chatId: nil,
            limit: 100,
            query: query,
            stickerType: .stickerTypeCustomEmoji,
        )
        async let catalog = try? service.searchStickers(
            emojis: keywords.joined(separator: " "),
            inputLanguageCodes: nil,
            limit: 100,
            offset: 0,
            query: query,
            stickerType: .stickerTypeCustomEmoji,
        )
        var seen = Set<TdInt64>()
        var stickers = [Sticker]()
        for sticker in await (installed?.stickers ?? []) + (catalog?.stickers ?? []) {
            guard let id = Self.customEmojiId(sticker), seen.insert(id).inserted else { continue }
            stickers.append(sticker)
            pickedStickers[id] = pickedStickers[id] ?? sticker
        }
        return (matchingEmojis, stickers)
    }

    /// Fetches the picked emoji that aren't known yet.
    func loadPicked(_ ids: [TdInt64]) async {
        let missing = ids.filter { pickedStickers[$0] == nil }
        guard !missing.isEmpty,
              let stickers = try? await service.getCustomEmojiStickers(customEmojiIds: missing) else { return }
        for sticker in stickers.stickers {
            if let id = Self.customEmojiId(sticker) {
                pickedStickers[id] = sticker
            }
        }
    }

    // MARK: Private

    private let chatId: Int64
    private let service: any TelegramService
}
