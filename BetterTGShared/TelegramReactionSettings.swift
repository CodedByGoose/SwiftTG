// TelegramReactionSettings.swift

import Foundation
@preconcurrency import TDLibKit

// MARK: - TelegramReactionSettings

/// Which reactions a group or channel allows, as its Reactions screen edits them.
struct TelegramReactionSettings: Equatable {
    // MARK: Lifecycle

    init() {}

    init(_ reactions: ChatAvailableReactions) {
        switch reactions {
        case .chatAvailableReactionsAll(let all):
            self.mode = .all
            self.maxReactionCount = all.maxReactionCount
        case .chatAvailableReactionsSome(let some):
            self.maxReactionCount = some.maxReactionCount
            for reaction in some.reactions {
                switch reaction {
                case .reactionTypeEmoji(let value):
                    picked.append(.emoji(value.emoji))
                case .reactionTypePaid:
                    self.allowsPaid = true
                case .reactionTypeCustomEmoji(let value):
                    picked.append(.custom(value.customEmojiId))
                }
            }
            self.mode = picked.isEmpty && !allowsPaid ? .none : .some
        }
    }

    // MARK: Internal

    enum Mode: Hashable {
        case all
        case some
        case none
    }

    /// A reaction the chat allows: a standard emoji or a custom one.
    enum Reaction: Hashable {
        case emoji(String)
        case custom(TdInt64)

        // MARK: Internal

        var customEmojiId: TdInt64? {
            if case .custom(let id) = self {
                id
            } else {
                nil
            }
        }
    }

    static let maxReactionCountRange = 1...11
    /// The most reactions Telegram lets a channel pick, the paid one included.
    static let maxReactionTotal = 100
    /// What Telegram ticks when a group switches to some reactions.
    static let defaultSomeEmojis = ["👍", "👎"]

    /// The allowed reactions when the mode is `.some`, in the order they were added, which is the
    /// order a channel shows them in, like Telegram.
    var picked = [Reaction]()
    var maxReactionCount = 11
    /// Paid reactions with Telegram Stars, which only channels can turn on.
    var allowsPaid = false
    /// The emoji Telegram offers as reactions, in its order. Not a setting, so not compared.
    var activeEmojis = [String]()

    var mode = Mode.all {
        didSet {
            // Like Telegram, choosing some reactions starts from thumbs up and thumbs down.
            if mode == .some, oldValue != .some {
                picked = Self.defaultSomeEmojis.map { .emoji($0) }
            }
        }
    }

    /// The emoji a group's Reactions screen lists: Telegram's, or until it sends them, the
    /// ticked ones.
    var listedEmojis: [String] {
        activeEmojis.isEmpty ? picked.compactMap(\.emoji) : activeEmojis
    }

    /// The reactions a channel's list shows, in order: every emoji while all are allowed.
    var allowed: [Reaction] {
        switch mode {
        case .all: activeEmojis.map { .emoji($0) }
        case .some: picked
        case .none: []
        }
    }

    var customEmojiIds: [TdInt64] {
        allowed.compactMap(\.customEmojiId)
    }

    /// Reactions on or off, as a channel's switch shows them. On allows every emoji.
    var isEnabled: Bool {
        get { mode != .none }
        set { mode = newValue ? .all : .none }
    }

    /// How many reactions are picked, for Telegram's limit of 100; like Telegram, the paid one
    /// counts too.
    var pickedCount: Int {
        allowed.count + (allowsPaid && mode != .none ? 1 : 0)
    }

    /// Whether this is every standard emoji and nothing else, which Telegram saves for a channel
    /// as all reactions.
    var isEveryEmoji: Bool {
        switch mode {
        case .all: true
        case .some:
            !activeEmojis.isEmpty && customEmojiIds.isEmpty
                && Set(picked.compactMap(\.emoji)) == Set(activeEmojis)
        case .none: false
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mode == rhs.mode
            && lhs.maxReactionCount == rhs.maxReactionCount
            && lhs.allowsPaid == rhs.allowsPaid
            && (lhs.mode != .some || lhs.picked == rhs.picked)
    }

    /// Whether a reaction can be used. Adding or removing one while all are allowed switches to
    /// the listed ones; a new one goes at the end.
    subscript(allows reaction: Reaction) -> Bool {
        get { allowed.contains(reaction) }
        set {
            if mode != .some {
                let current = allowed
                mode = .some
                picked = current
            }
            if newValue {
                if !picked.contains(reaction) {
                    picked.append(reaction)
                }
            } else {
                picked.removeAll { $0 == reaction }
            }
        }
    }

    /// Removes reactions from a channel's list by position.
    mutating func remove(atOffsets offsets: IndexSet) {
        let removed = offsets.map { allowed[$0] }
        for reaction in removed {
            self[allows: reaction] = false
        }
    }

    /// The value for TDLib. A group, like Telegram, always allows 11 per message and no paid
    /// ones, listing emoji in Telegram's order. A channel lists its reactions in its own order,
    /// the paid one first; ticking every emoji gives all reactions, as in Telegram.
    func chatAvailableReactions(isChannel: Bool) -> ChatAvailableReactions {
        guard isChannel else {
            switch mode {
            case .all:
                return .chatAvailableReactionsAll(ChatAvailableReactionsAll(maxReactionCount: 11))
            case .some:
                let emojis = Set(picked.compactMap(\.emoji))
                let ordered = activeEmojis.filter(emojis.contains) + emojis.subtracting(activeEmojis).sorted()
                return some(emojiReactions(ordered), maxReactionCount: 11)
            case .none:
                return some([], maxReactionCount: 11)
            }
        }
        let paid: [ReactionType] = allowsPaid ? [.reactionTypePaid] : []
        switch mode {
        case .none:
            return some([], maxReactionCount: maxReactionCount)
        case _ where isEveryEmoji && !allowsPaid:
            return .chatAvailableReactionsAll(ChatAvailableReactionsAll(maxReactionCount: maxReactionCount))
        case .all, .some:
            return some(paid + allowed.map(Self.reactionType), maxReactionCount: maxReactionCount)
        }
    }

    // MARK: Private

    private static func reactionType(_ reaction: Reaction) -> ReactionType {
        switch reaction {
        case .emoji(let emoji): .reactionTypeEmoji(ReactionTypeEmoji(emoji: emoji))
        case .custom(let id): .reactionTypeCustomEmoji(ReactionTypeCustomEmoji(customEmojiId: id))
        }
    }

    private func emojiReactions(_ emojis: [String]) -> [ReactionType] {
        emojis.map { .reactionTypeEmoji(ReactionTypeEmoji(emoji: $0)) }
    }

    private func some(_ reactions: [ReactionType], maxReactionCount: Int) -> ChatAvailableReactions {
        .chatAvailableReactionsSome(ChatAvailableReactionsSome(
            maxReactionCount: maxReactionCount,
            reactions: reactions,
        ))
    }
}

extension TelegramReactionSettings.Reaction {
    var emoji: String? {
        if case .emoji(let emoji) = self {
            emoji
        } else {
            nil
        }
    }
}
