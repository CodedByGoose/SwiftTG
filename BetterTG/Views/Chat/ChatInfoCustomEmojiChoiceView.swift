// ChatInfoCustomEmojiChoiceView.swift

import SwiftUI
import TDLibKit

/// Picks one custom emoji, like Telegram's logo and emoji status pickers: a way to remove it,
/// Telegram's defaults, then the user's emoji packs, and search. Picking one goes back.
struct ChatInfoCustomEmojiChoiceView: View {
    // MARK: Internal

    let title: LocalizedStringResource
    let removeTitle: LocalizedStringResource
    let source: ChatInfoCustomEmojiChoiceSource
    let store: TelegramCustomEmojiReactions
    let service: any TelegramService

    @Binding var selection: TdInt64

    var body: some View {
        Form {
            if normalizedQuery.isEmpty {
                browseSections
            } else {
                searchSections
            }
        }
        .navigationTitle(Text(title))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text(.commonSearch))
        .task { await load() }
        .task(id: normalizedQuery) { await search() }
    }

    // MARK: Private

    @Environment(\.dismiss) private var dismiss
    @State private var defaults: [Sticker]?
    @State private var query = ""
    @State private var results: [Sticker]?

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder private var browseSections: some View {
        if selection != 0 {
            Section {
                Button(removeTitle) { pick(0) }
            }
        }
        if let defaults {
            if !defaults.isEmpty {
                Section {
                    ForEach(defaults, id: \.id) { sticker in
                        if let id = TelegramCustomEmojiReactions.customEmojiId(sticker) {
                            ChatInfoChoiceRow(isSelected: id == selection) {
                                pick(id)
                            } content: {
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
        if let packs = store.packs, !packs.isEmpty {
            Section {
                ForEach(packs, id: \.id) { pack in
                    ChatInfoCustomEmojiChoicePack(
                        pack: pack,
                        store: store,
                        service: service,
                        selection: selection,
                        onPick: pick,
                    )
                }
            }
        }
    }

    @ViewBuilder private var searchSections: some View {
        if let results {
            if results.isEmpty {
                ContentUnavailableView(String(localized: .emojiSearchNoResults), systemImage: "magnifyingglass")
            } else {
                Section {
                    ForEach(results, id: \.id) { sticker in
                        if let id = TelegramCustomEmojiReactions.customEmojiId(sticker) {
                            ChatInfoChoiceRow(isSelected: id == selection) {
                                pick(id)
                            } content: {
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

    /// Like the reactions picker, waits for typing to pause before searching.
    private func search() async {
        results = nil
        guard !normalizedQuery.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let found = await store.search(normalizedQuery, among: []).stickers
        guard !Task.isCancelled else { return }
        results = found
    }

    private func load() async {
        defaults = await (try? source.defaults(service: service)) ?? []
        await store.loadPacks()
    }

    private func pick(_ id: TdInt64) {
        selection = id
        dismiss()
    }
}
