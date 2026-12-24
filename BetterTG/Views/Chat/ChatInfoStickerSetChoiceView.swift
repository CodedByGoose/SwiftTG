// ChatInfoStickerSetChoiceView.swift

import SwiftUI
import TDLibKit

/// Telegram's group sticker set and group emoji pack screen: type or paste a set's link, or pick
/// one of your own sets; the emoji pack can also be searched. The picked set opens its preview.
/// The emoji pack goes back to Appearance as it's picked; the sticker set saves with Done.
struct ChatInfoStickerSetChoiceView: View {
    // MARK: Lifecycle

    init(
        isEmoji: Bool,
        initialId: TdInt64,
        service: any TelegramService,
        onPick: @escaping (TdInt64) -> Void = { _ in },
        onSave: ((TdInt64) async throws -> Void)? = nil,
    ) {
        self.isEmoji = isEmoji
        self.initialId = initialId
        self.service = service
        self.onPick = onPick
        self.onSave = onSave
        _picked = State(initialValue: initialId)
    }

    // MARK: Internal

    var body: some View {
        Form {
            if normalizedQuery.isEmpty {
                choiceSections
            } else {
                searchSections
            }
        }
        .navigationTitle(Text(isEmoji ? .stickerSetChoiceEmojiTitle : .stickerSetChoiceStickerTitle))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SearchModifier(isEnabled: isEmoji, query: $query))
        .toolbar {
            if onSave != nil {
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(.commonDone, action: save)
                            .disabled(lookup == .searching || lookup == .notFound)
                    }
                }
            }
        }
        .task { await load() }
        .task(id: name) { await search() }
        .task(id: normalizedQuery) { await searchSets() }
        .onChange(of: name) { _, newName in
            // Like Telegram, a pasted t.me link keeps only the set's name.
            if let stripped = strippedLink(newName) {
                name = stripped
            }
        }
        .sheet(item: $previewed) { reference in
            TelegramStickerPackPreview(
                reference: reference,
                service: service,
                chatId: 0,
                onSelect: { _ in },
                preview: { sticker in
                    TelegramStickerView(sticker: sticker, service: service, maxSide: 76, playsAnimation: false)
                },
            )
        }
        .alert(Text(verbatim: ""), isPresented: $showsError) {} message: {
            Text(.commonErrorTryLater)
        }
    }

    // MARK: Private

    /// Like Telegram, only the emoji pack screen has search.
    private struct SearchModifier: ViewModifier {
        let isEnabled: Bool

        @Binding var query: String

        func body(content: Content) -> some View {
            if isEnabled {
                content.searchable(text: $query, prompt: Text(.commonSearch))
            } else {
                content
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var picked: TdInt64
    @State private var name = ""
    @State private var lookup = TelegramStickerSetLookup.none
    @State private var installed: [StickerSetInfo]?
    @State private var isSaving = false
    @State private var hasLoaded = false
    @State private var showsError = false
    @State private var previewed: TelegramStickerPackReference?
    @State private var query = ""
    @State private var results: [StickerSetInfo]?

    private let isEmoji: Bool
    private let initialId: TdInt64
    private let service: any TelegramService
    private let onPick: (TdInt64) -> Void
    private let onSave: ((TdInt64) async throws -> Void)?

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder private var choiceSections: some View {
        Section {
            HStack(spacing: 0) {
                Text(verbatim: isEmoji ? "t.me/addemoji/" : "t.me/addstickers/")
                    .foregroundStyle(.secondary)
                TextField(
                    isEmoji ? .stickerSetChoiceEmojiPlaceholder : .stickerSetChoiceStickerPlaceholder,
                    text: $name,
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            lookupRow
        } footer: {
            Text(isEmoji ? .stickerSetChoiceEmojiInfo : .stickerSetChoiceStickerInfo)
        }
        if let installed, !installed.isEmpty {
            Section {
                ForEach(installed, id: \.id) { set in
                    // Like Telegram, the picked set opens its preview.
                    ChatInfoChoiceRow(isSelected: set.id.rawValue == picked.rawValue) {
                        if set.id.rawValue == picked.rawValue {
                            previewed = TelegramStickerPackReference(id: set.id)
                        } else {
                            pick(set)
                        }
                    } content: {
                        LabeledContent(set.title, value: countText(set.size))
                    }
                }
            } header: {
                Text(isEmoji ? .stickerSetChoiceYourEmoji : .stickerSetChoiceYourStickers)
            }
        }
    }

    @ViewBuilder private var searchSections: some View {
        if let results {
            if results.isEmpty {
                ContentUnavailableView(String(localized: .emojiSearchNoResults), systemImage: "magnifyingglass")
            } else {
                Section {
                    ForEach(results, id: \.id) { set in
                        Button {
                            pick(set)
                            query = ""
                        } label: {
                            LabeledContent(set.title, value: countText(set.size))
                                .foregroundStyle(.primary)
                                .contentShape(.rect)
                        }
                    }
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var lookupRow: some View {
        switch lookup {
        case .none:
            EmptyView()
        case .searching:
            Text(.stickerSetChoiceSearching)
                .foregroundStyle(.secondary)
        case .notFound:
            VStack(alignment: .leading) {
                Text(isEmoji ? .stickerSetChoiceEmojiNotFound : .stickerSetChoiceNotFound)
                Text(.stickerSetChoiceNotFoundHelp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .found(let id, let title, let count):
            // Like Telegram: the pack opens its preview, and the X beside it clears it.
            HStack {
                Button {
                    previewed = TelegramStickerPackReference(id: TdInt64(id))
                } label: {
                    LabeledContent(title, value: countText(count))
                        .foregroundStyle(.primary)
                        .contentShape(.rect)
                }
                Button(.stickerSetChoiceRemove, systemImage: "xmark.circle.fill") { name = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            // For VoiceOver, one element: the pack, with Remove as its action.
            .accessibilityElement(children: .combine)
        }
    }

    /// The set's name from a pasted t.me or telegram.me link for this kind of set, else nil.
    private func strippedLink(_ text: String) -> String? {
        guard text.contains("/"),
              let url = URL(string: text) ?? URL(string: "http://" + text),
              url.host == "t.me" || url.host == "telegram.me" else { return nil }
        let prefix = isEmoji ? "/addemoji/" : "/addstickers/"
        guard url.path.hasPrefix(prefix) else { return nil }
        return String(url.path.dropFirst(prefix.count))
    }

    /// Like Telegram's emoji pack search: the user's packs, then Telegram's.
    private func searchSets() async {
        results = nil
        guard !normalizedQuery.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let type: StickerType = isEmoji ? .stickerTypeCustomEmoji : .stickerTypeRegular
        let local = try? await service.searchInstalledStickerSets(
            limit: 100,
            query: normalizedQuery,
            stickerType: type,
        )
        let remote = try? await service.searchStickerSets(query: normalizedQuery, stickerType: type)
        var seen = Set<TdInt64>()
        let found = ((local?.sets ?? []) + (remote?.sets ?? [])).filter { seen.insert($0.id).inserted }
        guard !Task.isCancelled else { return }
        results = found
    }

    private func countText(_ count: Int) -> String {
        String(localized: isEmoji ? .stickerSetChoiceEmojiCount(count) : .stickerSetCount(count))
    }

    private func load() async {
        let type: StickerType = isEmoji ? .stickerTypeCustomEmoji : .stickerTypeRegular
        if initialId != 0, name.isEmpty, let set = try? await service.getStickerSet(setId: initialId) {
            name = set.name
        }
        // Set with the name, so the lookup it starts sees it; before this the empty name mustn't
        // clear what's picked.
        hasLoaded = true
        installed = await (try? service.getInstalledStickerSets(stickerType: type))?.sets ?? []
    }

    /// Looks the typed name up after a short pause, like Telegram, and picks what it finds.
    private func search() async {
        guard hasLoaded else { return }
        let query = name.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            lookup = .none
            update(TdInt64(0))
            return
        }
        lookup = .searching
        do {
            try await Task.sleep(for: .milliseconds(300))
            let set = try await service.searchStickerSet(ignoreCache: false, name: query)
            guard isEmoji == (set.stickerType == .stickerTypeCustomEmoji) else {
                lookup = .notFound
                return
            }
            lookup = .found(id: set.id.rawValue, title: set.title, count: set.stickers.count)
            update(set.id)
        } catch is CancellationError {
            return
        } catch {
            lookup = .notFound
        }
    }

    private func pick(_ set: StickerSetInfo) {
        name = set.name
    }

    private func update(_ id: TdInt64) {
        guard id != picked else { return }
        picked = id
        if onSave == nil {
            onPick(id)
        }
    }

    private func save() {
        guard let onSave, picked != initialId else {
            dismiss()
            return
        }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await onSave(picked)
                dismiss()
            } catch {
                showsError = true
            }
        }
    }
}
