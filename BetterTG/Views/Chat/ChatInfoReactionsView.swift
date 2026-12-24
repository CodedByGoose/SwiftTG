// ChatInfoReactionsView.swift

import SwiftUI
import TDLibKit

/// Telegram's Reactions screen for a group or channel. Groups choose all, some or no reactions,
/// then tick emoji; channels switch reactions on, list their reactions in the order they were
/// added, and set how many a post can get and whether paid reactions are allowed. Like Telegram,
/// a group's choice applies on leaving; a channel's on Update Reactions, and leaving with changes
/// asks first.
struct ChatInfoReactionsView: View {
    // MARK: Lifecycle

    init(editor: TelegramCommunityEditor, isChannel: Bool, service: any TelegramService) {
        self.editor = editor
        self.isChannel = isChannel
        self.service = service
        _customEmoji = State(initialValue: TelegramCustomEmojiReactions(chatId: editor.chatId, service: service))
    }

    // MARK: Internal

    @Bindable var editor: TelegramCommunityEditor

    let isChannel: Bool
    let service: any TelegramService

    var body: some View {
        Form {
            if isChannel {
                channelSections
            } else {
                groupSections
            }
        }
        .onReceive(service.activeEmojiReactionsPublisher, perform: receiveActiveEmojis)
        .navigationTitle(Text(.chatInfoReactions))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ChatInfoUnsavedReactionsGuard(
            isGuarding: isChannel && editor.hasReactionChanges && editor.draft.reactions.mode != .none,
            isApplying: isApplying,
            onApply: { apply() },
            onDiscard: leave,
        ))
        .toolbar {
            if isChannel {
                ToolbarItem(placement: .bottomBar) {
                    Button { apply() } label: {
                        VStack {
                            Text(.chatReactionsUpdate)
                            // Like Telegram, the button says when the boost level is too low.
                            if let requiredLevel {
                                Text(.boostLevelRequired(requiredLevel))
                                    .font(.caption)
                            }
                        }
                    }
                    .disabled(isApplying)
                }
            }
        }
        .navigationDestination(isPresented: $showsCustomPicker) {
            ChatInfoCustomEmojiPickerView(reactions: $editor.draft.reactions, store: customEmoji, service: service)
        }
        .task(id: isChannel) {
            if isChannel {
                await customEmoji.loadBoostLevel()
            }
        }
        .task(id: editor.draft.reactions.customEmojiIds) {
            await customEmoji.loadPicked(editor.draft.reactions.customEmojiIds)
        }
        .task(id: reactions.listedEmojis) { await customEmoji.loadTitles(reactions.listedEmojis) }
        .sheet(item: $boostLevels, onDismiss: refreshBoostLevel) { store in
            ChatInfoBoostLevelsView(store: store) { toast = $0 }
        }
        .toast($toast)
        .alert(Text(verbatim: ""), isPresented: $showsError) {} message: {
            Text(.commonErrorTryLater)
        }
    }

    // MARK: Private

    @Environment(\.dismiss) private var dismiss
    @State private var customEmoji: TelegramCustomEmojiReactions
    @State private var showsCustomPicker = false
    @State private var isApplying = false
    @State private var showsError = false
    @State private var boostLevels: TelegramBoostLevels?
    @State private var toast: String?

    private var reactions: TelegramReactionSettings { editor.draft.reactions }

    /// The boost level the picked custom emoji need, when the channel is below it.
    private var requiredLevel: Int? {
        let count = reactions.customEmojiIds.count
        guard let level = customEmoji.boostLevel, count > level else { return nil }
        return count
    }

    @ViewBuilder private var groupSections: some View {
        Section {
            Picker(.chatInfoReactions, selection: $editor.draft.reactions.mode) {
                Text(.chatReactionsAll).tag(TelegramReactionSettings.Mode.all)
                Text(.chatReactionsSome).tag(TelegramReactionSettings.Mode.some)
                Text(.chatReactionsNone).tag(TelegramReactionSettings.Mode.none)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text(.chatReactionsAvailableHeader)
        } footer: {
            switch reactions.mode {
            case .all: Text(.chatReactionsAllFooter)
            case .some: Text(.chatReactionsSomeFooter)
            case .none: Text(.chatReactionsNoneFooter)
            }
        }
        if reactions.mode == .some {
            Section {
                ForEach(reactions.listedEmojis, id: \.self) { emoji in
                    Toggle(isOn: $editor.draft.reactions[allows: .emoji(emoji)]) {
                        ChatInfoReactionRow(reaction: .emoji(emoji), store: customEmoji, service: service)
                    }
                }
            } header: {
                Text(.chatReactionsAvailableHeader)
            }
        }
    }

    @ViewBuilder private var channelSections: some View {
        Section {
            Toggle(.chatReactionsAllow, isOn: $editor.draft.reactions.isEnabled)
        } footer: {
            Text(.chatReactionsAllowChannelFooter)
        }
        if reactions.mode != .none {
            Section {
                ForEach(reactions.allowed, id: \.self) { reaction in
                    ChatInfoReactionRow(reaction: reaction, store: customEmoji, service: service)
                }
                .onDelete { editor.draft.reactions.remove(atOffsets: $0) }
                Button(.chatReactionsAddCustom) { showsCustomPicker = true }
            } header: {
                Text(.chatReactionsAvailableHeader)
            } footer: {
                Text(AttributedString(localized: .chatReactionsCustomFooter))
                    .environment(\.openURL, OpenURLAction { _ in
                        openStickersBot()
                        return .handled
                    })
            }
            Section {
                Stepper(
                    value: $editor.draft.reactions.maxReactionCount,
                    in: TelegramReactionSettings.maxReactionCountRange,
                ) {
                    Text(.chatReactionsMaxCountValue(reactions.maxReactionCount))
                }
            } header: {
                Text(.chatReactionsMaxCountHeader)
            } footer: {
                Text(.chatReactionsMaxCountFooter)
            }
            if editor.canEnablePaidReactions {
                Section {
                    Toggle(.chatReactionsPaid, isOn: $editor.draft.reactions.allowsPaid)
                } footer: {
                    Text(AttributedString(localized: .chatReactionsPaidFooter))
                }
            }
        }
    }

    /// Like Telegram, the boost screen saying the level the custom emoji need.
    private func showBoostLevels(_ level: Int) {
        boostLevels = TelegramBoostLevels(
            chatId: editor.chatId,
            isOwner: true,
            reason: (.customReactions(count: reactions.customEmojiIds.count), level),
            service: service,
        )
    }

    private func refreshBoostLevel() {
        Task { await customEmoji.loadBoostLevel() }
    }

    /// Update Reactions: applies, then leaves. Like Telegram, too many custom emoji for the
    /// boost level open the boost screen instead.
    private func apply() {
        if let requiredLevel {
            showBoostLevels(requiredLevel)
            return
        }
        isApplying = true
        Task {
            defer { isApplying = false }
            do {
                try await editor.applyReactions()
                dismiss()
            } catch {
                // Like Telegram, a generic failure, unless the boost level is too low.
                if let error = error as? TDLibKit.Error, error.message == "BOOSTS_REQUIRED" {
                    showBoostLevels(reactions.customEmojiIds.count)
                } else {
                    showsError = true
                }
            }
        }
    }

    /// Like Telegram, "create your own" opens the @stickers bot.
    private func openStickersBot() {
        Task {
            guard case .chatTypePrivate(let type) = try? await service.searchPublicChat(username: "stickers").type,
                  let chat = await RootVM.shared.getPrivateCustomChat(userId: type.userId)
            else { return }
            RootVM.shared.navigate(to: .customChat(chat, messageId: nil))
        }
    }

    private func leave() {
        editor.discardReactions()
        dismiss()
    }

    private func receiveActiveEmojis(_ emojis: [String]) {
        if !emojis.isEmpty {
            editor.setActiveReactionEmojis(emojis)
        }
    }
}
