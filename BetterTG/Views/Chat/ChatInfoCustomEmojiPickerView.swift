// ChatInfoCustomEmojiPickerView.swift

import SwiftUI
import TDLibKit

/// Telegram's reaction picker for a channel: the standard reactions, then the user's emoji packs,
/// each a disclosure group, with search. Like Telegram, a channel can pick 100 reactions in all,
/// and a custom emoji past what its boost level allows is still added, with a warning.
struct ChatInfoCustomEmojiPickerView: View {
    // MARK: Internal

    @Binding var reactions: TelegramReactionSettings

    let store: TelegramCustomEmojiReactions
    let service: any TelegramService

    var body: some View {
        Form {
            if normalizedQuery.isEmpty {
                browseSections
            } else {
                searchSections
            }
        }
        .navigationTitle(Text(.chatReactionsAddCustom))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text(.commonSearch))
        .task { await store.loadPacks() }
        .task(id: reactions.activeEmojis) { await store.loadTitles(reactions.activeEmojis) }
        .task(id: normalizedQuery) { await search() }
        .toast($toast)
    }

    // MARK: Private

    @State private var toast: String?
    @State private var query = ""
    @State private var results: (emojis: [String], stickers: [Sticker])?

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder private var browseSections: some View {
        Section {
            ForEach(reactions.activeEmojis, id: \.self) { emoji in
                Toggle(isOn: picked(.emoji(emoji))) {
                    ChatInfoReactionRow(reaction: .emoji(emoji), store: store, service: service)
                }
            }
        }
        if let packs = store.packs {
            ForEach(packs, id: \.id) { pack in
                Section {
                    ChatInfoCustomEmojiPackGroup(pack: pack, store: store, service: service) { picked(.custom($0)) }
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var searchSections: some View {
        if let results {
            if results.emojis.isEmpty, results.stickers.isEmpty {
                ContentUnavailableView(String(localized: .emojiSearchNoResults), systemImage: "magnifyingglass")
            } else {
                Section {
                    ForEach(results.emojis, id: \.self) { emoji in
                        Toggle(isOn: picked(.emoji(emoji))) {
                            ChatInfoReactionRow(reaction: .emoji(emoji), store: store, service: service)
                        }
                    }
                    ForEach(results.stickers, id: \.id) { sticker in
                        if let id = TelegramCustomEmojiReactions.customEmojiId(sticker) {
                            Toggle(isOn: picked(.custom(id))) {
                                ChatInfoCustomEmojiRow(sticker: sticker, service: service)
                            }
                        }
                    }
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
        }
    }

    private func search() async {
        results = nil
        guard !normalizedQuery.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let found = await store.search(normalizedQuery, among: reactions.activeEmojis)
        guard !Task.isCancelled else { return }
        results = found
    }

    private func picked(_ reaction: TelegramReactionSettings.Reaction) -> Binding<Bool> {
        Binding {
            reactions[allows: reaction]
        } set: { isPicked in
            if isPicked {
                add(reaction)
            } else {
                reactions[allows: reaction] = false
            }
        }
    }

    private func add(_ reaction: TelegramReactionSettings.Reaction) {
        guard reactions.pickedCount < TelegramReactionSettings.maxReactionTotal else {
            toast = String(localized: .chatReactionsMaxReached)
            return
        }
        reactions[allows: reaction] = true
        // Like Telegram, a custom emoji past the boost level is added, with a warning.
        let count = reactions.customEmojiIds.count
        if reaction.customEmojiId != nil, let level = store.boostLevel, count > level {
            toast = String(localized: .chatReactionsBoostRequired(count, count))
        }
    }
}
