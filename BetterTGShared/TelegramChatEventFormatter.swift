// TelegramChatEventFormatter.swift

import Foundation
@preconcurrency import TDLibKit

/// Puts a group or channel's recent actions into words with Telegram-iOS's wording, looking up the
/// people and chats they mention and keeping what each entry can open.
@MainActor final class TelegramChatEventFormatter {
    // MARK: Lifecycle

    init(isChannel: Bool, service: any TelegramService) {
        self.isChannel = isChannel
        self.service = service
    }

    // MARK: Internal

    /// Nil for an action Telegram doesn't show, such as the former owner losing ownership.
    func entry(_ event: ChatEvent) async -> TelegramChatEventEntry? {
        var entry = TelegramChatEventEntry(
            id: event.id.rawValue,
            date: Date(timeIntervalSince1970: TimeInterval(event.date)),
        )
        switch event.memberId {
        case .messageSenderUser(let user): entry.actorUserId = user.userId
        case .messageSenderChat(let chat): entry.actorChatId = chat.chatId
        }
        entry.actorName = await name(of: event.memberId)
        if let userId = entry.actorUserId, await userId == antiSpamBotUserId() {
            entry.isAntiSpam = true
        }
        guard let description = await describe(event.action, actor: entry.actorName, entry: &entry) else {
            return nil
        }
        entry.summary = description.summary
        entry.detail = description.detail
        entry.previous = description.previous
        return entry
    }

    // MARK: Private

    private struct Description {
        let summary: String
        var detail: String?
        var previous: String?
    }

    private let isChannel: Bool
    private let service: any TelegramService
    private var userNames = [Int64: String]()
    private var chatTitles = [Int64: String]()
    private var usernames = [Int64: String]()
    private var cachedAntiSpamBotUserId: Int64?
    /// Custom emoji ids and the standard emoji Telegram pairs with them.
    private var customEmojis = [TdInt64: String]()

    /// What a restricted member may do; everything for anyone else.
    private static func restrictedPermissions(_ status: ChatMemberStatus)
    -> (permissions: ChatPermissions?, isRestricted: Bool) {
        if case .chatMemberStatusRestricted(let value) = status {
            return (value.permissions, true)
        }
        return (nil, false)
    }

    private static func adminRights(_ status: ChatMemberStatus) -> ChatAdministratorRights? {
        if case .chatMemberStatusAdministrator(let value) = status {
            return value.rights
        }
        return nil
    }

    /// Telegram's list of permission changes: "-" for what's now forbidden, "+" for what's allowed.
    /// Like Unigram, media changes are listed by type; Telegram-iOS doesn't show them.
    /// `wasBanned`: everything was forbidden before. `forMember`: one member's restrictions, where
    /// Telegram says "Edit Member Tag" rather than "Edit Member Tags".
    private static func permissionChanges(
        from old: ChatPermissions?,
        to new: ChatPermissions?,
        wasBanned: Bool = false,
        forMember: Bool = false,
    ) -> [String] {
        let names: [(KeyPath<ChatPermissions, Bool>, LocalizedStringResource)] = [
            (\.canSendBasicMessages, .recentActionRightSendMessages),
            (\.canSendPhotos, .chatPermissionsSendPhotos),
            (\.canSendVideos, .chatPermissionsSendVideos),
            (\.canSendAudios, .chatPermissionsSendMusic),
            (\.canSendDocuments, .chatPermissionsSendFiles),
            (\.canSendVoiceNotes, .chatPermissionsSendVoiceMessages),
            (\.canSendVideoNotes, .chatPermissionsSendVideoMessages),
            (\.canSendOtherMessages, .recentActionRightSendStickers),
            (\.canAddLinkPreviews, .recentActionRightEmbedLinks),
            (\.canSendPolls, .recentActionRightSendPolls),
            (\.canReactToMessages, .recentActionRightSendReactions),
            (\.canInviteUsers, .recentActionRightAddMembers),
            (\.canEditTag, forMember ? .recentActionRightEditTag : .recentActionRightEditTags),
            (\.canPinMessages, .recentActionRightPinMessages),
            (\.canCreateTopics, .recentActionRightManageTopics),
            (\.canChangeInfo, .recentActionRightChangeInfo),
        ]
        var lines = [String]()
        for (keyPath, name) in names {
            let was = !wasBanned && (old?[keyPath: keyPath] ?? true)
            let now = new?[keyPath: keyPath] ?? true
            if was, !now {
                lines.append(String(localized: .recentActionRightRemoved(String(localized: name))))
            } else if !was, now {
                lines.append(String(localized: .recentActionRightAdded(String(localized: name))))
            }
        }
        return lines
    }

    /// Telegram's admin privileges, in its order, for channels or groups.
    private static func adminRightNames(isChannel: Bool) -> [(
        KeyPath<ChatAdministratorRights, Bool>,
        LocalizedStringResource,
    )] {
        if isChannel {
            return [
                (\.canChangeInfo, .recentActionRightChangeInfo),
                (\.canPostMessages, .recentActionRightPostMessages),
                (\.canDeleteMessages, .recentActionRightDeleteMessagesOfOthers),
                (\.canEditMessages, .recentActionRightEditMessages),
                (\.canPostStories, .recentActionRightPostStories),
                (\.canDeleteStories, .recentActionRightDeleteStories),
                (\.canEditStories, .recentActionRightEditStories),
                (\.canInviteUsers, .recentActionRightInviteViaLink),
                (\.canManageTags, .recentActionRightEditTags),
                (\.canPinMessages, .recentActionRightPinMessages),
                (\.canPromoteMembers, .recentActionRightAddAdmins),
                (\.canManageDirectMessages, .recentActionRightManageDirect),
                (\.canManageVideoChats, .recentActionRightManageLiveStreams),
            ]
        }
        return [
            (\.canChangeInfo, .recentActionRightChangeInfo),
            (\.canDeleteMessages, .recentActionRightDeleteMessages),
            (\.canPostStories, .recentActionRightPostStories),
            (\.canDeleteStories, .recentActionRightDeleteStories),
            (\.canEditStories, .recentActionRightEditStories),
            (\.canRestrictMembers, .recentActionRightBanUsers),
            (\.canInviteUsers, .recentActionRightInviteViaLink),
            (\.canManageTags, .recentActionRightEditTags),
            (\.canPinMessages, .recentActionRightPinMessages),
            (\.canManageTopics, .recentActionRightManageTopics),
            (\.isAnonymous, .recentActionRightRemainAnonymous),
            (\.canPromoteMembers, .recentActionRightAddAdmins),
            (\.canManageVideoChats, .recentActionRightManageVoiceChats),
        ]
    }

    /// "+" for privileges gained, "-" for those lost.
    private static func rightChanges<Rights>(
        _ names: [(KeyPath<Rights, Bool>, LocalizedStringResource)],
        old: Rights?,
        new: Rights?,
    ) -> [String] {
        var lines = [String]()
        for (keyPath, name) in names {
            let was = old?[keyPath: keyPath] ?? false
            let now = new?[keyPath: keyPath] ?? false
            if !was, now {
                lines.append(String(localized: .recentActionRightAdded(String(localized: name))))
            } else if was, !now {
                lines.append(String(localized: .recentActionRightRemoved(String(localized: name))))
            }
        }
        return lines
    }

    private static func copyableText(_ content: MessageContent) -> String? {
        let text: String? =
            switch content {
            case .messageText(let value): value.text.text
            case .messagePhoto(let value): value.caption.text
            case .messageVideo(let value): value.caption.text
            case .messageAnimation(let value): value.caption.text
            case .messageDocument(let value): value.caption.text
            case .messageAudio(let value): value.caption.text
            case .messageVoiceNote(let value): value.caption.text
            default: nil
            }
        return text?.isEmpty == false ? text : nil
    }

    /// The file a message's media is, to tell a new caption from new media.
    private static func mediaFileId(_ content: MessageContent) -> String? {
        switch content {
        case .messagePhoto(let value): value.photo.sizes.last?.photo.remote.uniqueId
        case .messageVideo(let value): value.video.video.remote.uniqueId
        case .messageAnimation(let value): value.animation.animation.remote.uniqueId
        case .messageDocument(let value): value.document.document.remote.uniqueId
        case .messageAudio(let value): value.audio.audio.remote.uniqueId
        case .messageVoiceNote(let value): value.voiceNote.voice.remote.uniqueId
        default: nil
        }
    }

    /// An invite link as Telegram writes it in Recent Actions: the link, without "https://".
    private static func inviteLinkText(_ link: ChatInviteLink) -> String {
        link.inviteLink.replacingOccurrences(of: "https://", with: "")
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func describe(
        _ action: ChatEventAction,
        actor: String,
        entry: inout TelegramChatEventEntry,
    ) async -> Description? {
        switch action {
        case .chatEventMessageEdited(let value):
            await attach(value.newMessage, to: &entry)
            // Like Telegram: "caption" only when the media itself stayed the same.
            let oldFile = Self.mediaFileId(value.oldMessage.content)
            let isCaption = oldFile != nil && oldFile == Self.mediaFileId(value.newMessage.content)
            let old = telegramMessageContentDescription(value.oldMessage)
            return Description(
                summary: String(localized: isCaption
                    ? .recentActionCaptionEdited(actor)
                    : .recentActionMessageEdited(actor)),
                detail: telegramMessageContentDescription(value.newMessage),
                previous: String(localized: .recentActionOriginalMessage(old)),
            )
        case .chatEventMessageDeleted(let value):
            await attach(value.message, to: &entry)
            entry.isDeletion = true
            return Description(
                summary: String(localized: .recentActionMessageDeleted(actor)),
                detail: telegramMessageContentDescription(value.message),
            )
        case .chatEventMessagePinned(let value):
            await attach(value.message, to: &entry)
            return Description(
                summary: String(localized: .recentActionMessagePinned(actor)),
                detail: telegramMessageContentDescription(value.message),
            )
        case .chatEventMessageUnpinned(let value):
            await attach(value.message, to: &entry)
            return Description(
                summary: String(localized: .recentActionMessageUnpinned(actor)),
                detail: telegramMessageContentDescription(value.message),
            )
        case .chatEventPollStopped(let value):
            await attach(value.message, to: &entry)
            return Description(
                summary: String(localized: .recentActionPollStopped(actor)),
                detail: telegramMessageContentDescription(value.message),
            )
        case .chatEventMemberJoined:
            return Description(summary: String(localized: isChannel
                    ? .recentActionJoinedChannel(actor)
                    : .recentActionJoinedGroup(actor)))
        case .chatEventMemberJoinedByInviteLink(let value):
            attach(value.inviteLink, to: &entry)
            let title = Self.inviteLinkText(value.inviteLink)
            return Description(summary: String(localized: value.viaChatFolderInviteLink
                    ? .recentActionJoinedViaFolderLink(actor, title)
                    : .recentActionJoinedViaLink(actor, title)))
        case .chatEventMemberJoinedByRequest(let value):
            let approver = await userName(value.approverUserId)
            if let link = value.inviteLink {
                attach(link, to: &entry)
                return Description(summary: String(localized: .recentActionJoinedViaRequestLink(
                    actor,
                    Self.inviteLinkText(link),
                    approver,
                )))
            }
            return Description(summary: String(localized: .recentActionJoinedViaRequest(actor, approver)))
        case .chatEventMemberInvited(let value):
            // Like Telegram, without their @username.
            return await Description(summary: String(localized: .recentActionInvited(
                actor,
                mention(value.userId, withUsername: false, in: &entry),
            )))
        case .chatEventMemberLeft:
            return Description(summary: String(localized: isChannel
                    ? .recentActionLeftChannel(actor)
                    : .recentActionLeftGroup(actor)))
        case .chatEventMemberPromoted(let value):
            return await promotion(value, actor: actor, member: mention(value.userId, in: &entry))
        case .chatEventMemberRestricted(let value):
            let member: String =
                if case .messageSenderUser(let user) = value.memberId {
                    await mention(user.userId, in: &entry)
                } else {
                    await name(of: value.memberId)
                }
            return restriction(value, actor: actor, member: member)
        case .chatEventMemberTagChanged(let value):
            // Like Telegram, a removed tag reads the same, with no tag below.
            let tag = value.newTag.isEmpty ? nil : value.newTag
            if value.userId == entry.actorUserId {
                return Description(summary: String(localized: .recentActionTagChangedOwn(actor)), detail: tag)
            }
            let member = await mention(value.userId, in: &entry)
            return Description(summary: String(localized: .recentActionTagChanged(actor, member)), detail: tag)
        case .chatEventMemberSubscriptionExtended:
            return Description(summary: String(localized: .recentActionSubscriptionExtended(actor)))
        case .chatEventAvailableReactionsChanged(let value):
            return await Description(summary: reactions(value.newAvailableReactions, actor: actor))
        case .chatEventBackgroundChanged(let value):
            return Description(summary: value.newBackground == nil
                ? String(localized: .recentActionBackgroundRemoved(actor))
                : String(localized: .recentActionBackgroundChanged(actor)))
        case .chatEventDescriptionChanged(let value):
            // Like Telegram, the new description can be copied.
            entry.messageText = value.newDescription.isEmpty ? nil : value.newDescription
            return Description(
                summary: String(localized: isChannel
                    ? .recentActionChannelDescriptionChanged(actor)
                    : .recentActionGroupDescriptionChanged(actor)),
                detail: value.newDescription.isEmpty ? nil : value.newDescription,
                previous: value.oldDescription.isEmpty
                    ? nil
                    : String(localized: .recentActionPreviousDescription(value.oldDescription)),
            )
        case .chatEventEmojiStatusChanged(let value):
            // Like Telegram, the new status's emoji.
            guard let status = value.newEmojiStatus else {
                return Description(summary: String(localized: .recentActionEmojiStatusRemoved(actor)))
            }
            let emojiId =
                switch status.type {
                case .emojiStatusTypeCustomEmoji(let type): type.customEmojiId
                case .emojiStatusTypeUpgradedGift(let type): type.modelCustomEmojiId
                }
            return await Description(summary: String(localized: .recentActionEmojiStatusSet(
                actor,
                customEmojiText(emojiId),
            )))
        case .chatEventLinkedChatChanged(let value):
            return await Description(summary: linkedChat(value, actor: actor))
        case .chatEventLocationChanged(let value):
            // Like Telegram, a removed location isn't shown.
            guard let location = value.newLocation else { return nil }
            let address = location.address.replacingOccurrences(of: "\n", with: ", ")
            return Description(summary: String(localized: .recentActionLocationChanged(actor, address)))
        case .chatEventMessageAutoDeleteTimeChanged(let value):
            if value.newMessageAutoDeleteTime == 0 {
                return Description(summary: String(localized: .recentActionAutoDeleteOff(actor)))
            }
            let duration = Duration.seconds(value.newMessageAutoDeleteTime)
                .formatted(.units(allowed: [.weeks, .days, .hours, .minutes, .seconds], width: .wide))
            return Description(summary: String(localized: .recentActionAutoDeleteSet(actor, duration)))
        case .chatEventPermissionsChanged(let value):
            let changes = Self.permissionChanges(from: value.oldPermissions, to: value.newPermissions)
            return Description(
                summary: String(localized: .recentActionPermissionsChanged(actor)),
                detail: changes.isEmpty ? nil : changes.joined(separator: "\n"),
            )
        case .chatEventPhotoChanged(let value):
            // Like Telegram: a video when the photo moves, and channels without who did it.
            let isVideo = value.newPhoto?.animation != nil
            if isChannel {
                return Description(summary: String(localized: value.newPhoto == nil
                        ? .recentActionChannelPhotoRemoved
                        : isVideo ? .recentActionChannelVideoChanged : .recentActionChannelPhotoChanged))
            }
            return Description(summary: String(localized: value.newPhoto == nil
                    ? .recentActionGroupPhotoRemoved(actor)
                    : isVideo ? .recentActionGroupVideoChanged(actor) : .recentActionGroupPhotoChanged(actor)))
        case .chatEventSlowModeDelayChanged(let value):
            return Description(summary: value.newSlowModeDelay == 0
                ? String(localized: .recentActionSlowModeOff(actor))
                : String(localized: .recentActionSlowModeSet(
                    actor,
                    telegramSlowModeDescription(value.newSlowModeDelay),
                )))
        case .chatEventStickerSetChanged(let value):
            entry.stickerSetId = value.newStickerSetId.rawValue == 0 ? nil : value.newStickerSetId.rawValue
            return Description(summary: value.newStickerSetId.rawValue == 0
                ? String(localized: .recentActionStickerSetRemoved(actor))
                : String(localized: .recentActionStickerSetChanged(actor)))
        case .chatEventCustomEmojiStickerSetChanged(let value):
            entry.stickerSetId = value.newStickerSetId.rawValue == 0 ? nil : value.newStickerSetId.rawValue
            return Description(summary: value.newStickerSetId.rawValue == 0
                ? String(localized: .recentActionEmojiPackRemoved(actor))
                : String(localized: .recentActionEmojiPackChanged(actor)))
        case .chatEventTitleChanged(let value):
            // Like Telegram, channels without who did it.
            return Description(summary: String(localized: isChannel
                    ? .recentActionChannelTitleUpdated(value.newTitle)
                    : .recentActionGroupRenamed(actor, value.newTitle)))
        case .chatEventUsernameChanged(let value):
            if !value.newUsername.isEmpty {
                entry.url = URL(string: telegramPublicLink(username: value.newUsername))
                entry.messageText = telegramPublicLink(username: value.newUsername)
            }
            return username(new: value.newUsername, old: value.oldUsername, actor: actor)
        case .chatEventActiveUsernamesChanged(let value):
            // Like Telegram: "Empty" when there are none left, and the links before.
            let links = value.newUsernames.map(telegramPublicLink(username:)).joined(separator: "\n")
            let oldLinks = value.oldUsernames.map(telegramPublicLink(username:)).joined(separator: "\n")
            entry.url = value.newUsernames.first.flatMap { URL(string: telegramPublicLink(username: $0)) }
            entry.messageText = links.isEmpty ? nil : links
            return Description(
                summary: String(localized: isChannel
                    ? .recentActionChannelLinksChanged(actor)
                    : .recentActionGroupLinksChanged(actor)),
                detail: links.isEmpty ? String(localized: .recentActionEmptyLink) : links,
                previous: value.oldUsernames.isEmpty
                    ? nil
                    : String(localized: value.oldUsernames.count == 1
                        ? .recentActionPreviousLink(oldLinks)
                        : .recentActionPreviousLinks(oldLinks)),
            )
        case .chatEventAccentColorChanged:
            return Description(summary: String(localized: .recentActionNameColourChanged(actor)))
        case .chatEventProfileAccentColorChanged:
            return Description(summary: String(localized: .recentActionProfileColourChanged(actor)))
        case .chatEventHasProtectedContentToggled(let value):
            return Description(summary: value.hasProtectedContent
                ? String(localized: .recentActionSavingRestricted(actor))
                : String(localized: .recentActionSavingAllowed(actor)))
        case .chatEventInvitesToggled(let value):
            return Description(summary: value.canInviteUsers
                ? String(localized: .recentActionInvitesOn(actor))
                : String(localized: .recentActionInvitesOff(actor)))
        case .chatEventIsAllHistoryAvailableToggled(let value):
            return Description(summary: value.isAllHistoryAvailable
                ? String(localized: .recentActionHistoryVisible(actor))
                : String(localized: .recentActionHistoryHidden(actor)))
        case .chatEventHasAggressiveAntiSpamEnabledToggled(let value):
            return Description(summary: value.hasAggressiveAntiSpamEnabled
                ? String(localized: .recentActionAntiSpamOn(actor))
                : String(localized: .recentActionAntiSpamOff(actor)))
        case .chatEventSignMessagesToggled(let value):
            return Description(summary: value.signMessages
                ? String(localized: .recentActionSignaturesOn(actor))
                : String(localized: .recentActionSignaturesOff(actor)))
        case .chatEventShowMessageSenderToggled(let value):
            return Description(summary: value.showMessageSender
                ? String(localized: .recentActionAuthorProfilesOn(actor))
                : String(localized: .recentActionAuthorProfilesOff(actor)))
        case .chatEventAutomaticTranslationToggled(let value):
            return Description(summary: value.hasAutomaticTranslation
                ? String(localized: .recentActionTranslationOn(actor))
                : String(localized: .recentActionTranslationOff(actor)))
        case .chatEventInviteLinkEdited(let value):
            attach(value.newInviteLink, to: &entry)
            return Description(summary: String(localized: .recentActionInviteLinkEdited(
                actor,
                Self.inviteLinkText(value.newInviteLink),
            )))
        case .chatEventInviteLinkRevoked(let value):
            attach(value.inviteLink, to: &entry)
            return Description(summary: String(localized: .recentActionInviteLinkRevoked(
                actor,
                Self.inviteLinkText(value.inviteLink),
            )))
        case .chatEventInviteLinkDeleted(let value):
            attach(value.inviteLink, to: &entry)
            return Description(summary: String(localized: .recentActionInviteLinkDeleted(
                actor,
                Self.inviteLinkText(value.inviteLink),
            )))
        case .chatEventVideoChatCreated:
            return Description(summary: String(localized: isChannel
                    ? .recentActionLiveStreamStarted(actor)
                    : .recentActionVideoChatStarted(actor)))
        case .chatEventVideoChatEnded:
            return Description(summary: String(localized: isChannel
                    ? .recentActionLiveStreamEnded(actor)
                    : .recentActionVideoChatEnded(actor)))
        case .chatEventVideoChatMuteNewParticipantsToggled(let value):
            return Description(summary: value.muteNewParticipants
                ? String(localized: .recentActionNewParticipantsMuted(actor))
                : String(localized: .recentActionNewParticipantsCanSpeak(actor)))
        case .chatEventVideoChatParticipantIsMutedToggled(let value):
            let participant = await name(of: value.participantId)
            return Description(summary: value.isMuted
                ? String(localized: .recentActionParticipantMuted(actor, participant))
                : String(localized: .recentActionParticipantUnmuted(actor, participant)))
        case .chatEventVideoChatParticipantVolumeLevelChanged(let value):
            let participant = await name(of: value.participantId)
            let volume = (Double(value.volumeLevel) / 10000).formatted(.percent)
            return Description(summary: String(localized: .recentActionParticipantVolume(actor, participant, volume)))
        case .chatEventIsForumToggled(let value):
            return Description(summary: value.isForum
                ? String(localized: .recentActionTopicsOn(actor))
                : String(localized: .recentActionTopicsOff(actor)))
        case .chatEventForumTopicCreated(let value):
            return Description(summary: String(localized: .recentActionTopicCreated(actor, value.topicInfo.name)))
        case .chatEventForumTopicEdited(let value):
            // Like Telegram; any other change reads as a rename.
            let old = value.oldTopicInfo.name
            let new = value.newTopicInfo.name
            let oldIcon = value.oldTopicInfo.icon.customEmojiId
            let newIcon = value.newTopicInfo.icon.customEmojiId
            if oldIcon != newIcon, newIcon.rawValue == 0 {
                return Description(summary: old == new
                    ? String(localized: .recentActionTopicRemovedIcon(actor, new))
                    : String(localized: .recentActionTopicRenamedWithRemovedIcon(actor, old, new)))
            }
            if oldIcon != newIcon {
                let icon = await customEmojiText(newIcon)
                return Description(summary: old == new
                    ? String(localized: .recentActionTopicChangedIcon(actor, new, icon))
                    : String(localized: .recentActionTopicRenamedWithIcon(actor, old, new, icon)))
            }
            return Description(summary: String(localized: .recentActionTopicRenamed(actor, old, new)))
        case .chatEventForumTopicToggleIsClosed(let value):
            return Description(summary: value.topicInfo.isClosed
                ? String(localized: .recentActionTopicClosed(actor, value.topicInfo.name))
                : String(localized: .recentActionTopicReopened(actor, value.topicInfo.name)))
        case .chatEventForumTopicToggleIsHidden(let value):
            return Description(summary: value.topicInfo.isHidden
                ? String(localized: .recentActionTopicHidden(actor, value.topicInfo.name))
                : String(localized: .recentActionTopicUnhidden(actor, value.topicInfo.name)))
        case .chatEventForumTopicDeleted(let value):
            return Description(summary: String(localized: .recentActionTopicDeleted(actor, value.topicInfo.name)))
        case .chatEventForumTopicPinned(let value):
            if let topic = value.newTopicInfo {
                return Description(summary: String(localized: .recentActionTopicPinned(actor, topic.name)))
            }
            return Description(summary: String(localized: .recentActionTopicUnpinned(
                actor,
                value.oldTopicInfo?.name ?? "",
            )))
        }
    }

    /// Like Telegram: ownership moving, someone promoted or demoted, or which privileges changed.
    private func promotion(_ value: ChatEventMemberPromoted, actor: String, member: String) -> Description? {
        switch (value.oldStatus, value.newStatus) {
        case (.chatMemberStatusCreator, .chatMemberStatusCreator(let new)):
            // Only Remain Anonymous can change for the owner, and only groups show it.
            guard case .chatMemberStatusCreator(let old) = value.oldStatus,
                  !isChannel, old.isAnonymous != new.isAnonymous else { return nil }
            let right = String(localized: .recentActionRightRemainAnonymous)
            return Description(
                summary: String(localized: .recentActionAdminRightsChanged(actor, member)),
                detail: String(localized: new.isAnonymous
                    ? .recentActionRightAdded(right)
                    : .recentActionRightRemoved(right)),
            )
        case (.chatMemberStatusCreator, _):
            // Telegram hides the former owner's entry after ownership moves.
            return nil
        case (_, .chatMemberStatusCreator):
            return Description(summary: String(localized: .recentActionOwnershipTransferred(actor, member)))
        default:
            break
        }
        let names = Self.adminRightNames(isChannel: isChannel)
        let old = Self.adminRights(value.oldStatus)
        let new = Self.adminRights(value.newStatus)
        let hadRights = old.map { rights in names.contains { rights[keyPath: $0.0] } } ?? false
        let hasRights = new.map { rights in names.contains { rights[keyPath: $0.0] } } ?? false
        // Promoted or demoted only without any privileges; losing them all is demoted, without a list.
        switch (hadRights, hasRights) {
        case (false, false):
            if old == nil, new != nil {
                return Description(summary: String(localized: .recentActionPromoted(actor, member)))
            }
            if old != nil, new == nil {
                return Description(summary: String(localized: .recentActionDemoted(actor, member)))
            }
            return nil
        case (true, false):
            return Description(summary: String(localized: .recentActionDemoted(actor, member)))
        default:
            let changes = Self.rightChanges(names, old: old, new: new)
            guard !changes.isEmpty else { return nil }
            return Description(
                summary: String(localized: .recentActionAdminRightsChanged(actor, member)),
                detail: changes.joined(separator: "\n"),
            )
        }
    }

    /// Like Telegram: banned, unbanned, or until when and which permissions changed.
    private func restriction(_ value: ChatEventMemberRestricted, actor: String, member: String) -> Description {
        if case .chatMemberStatusBanned = value.newStatus {
            return Description(summary: String(localized: .recentActionBanned(actor, member)))
        }
        // Like Telegram, only channels say unbanned; a group lists what's allowed again.
        let wasBanned =
            if case .chatMemberStatusBanned = value.oldStatus {
                true
            } else {
                false
            }
        if wasBanned, isChannel {
            return Description(summary: String(localized: .recentActionUnbanned(actor, member)))
        }
        let old = Self.restrictedPermissions(value.oldStatus)
        let new = Self.restrictedPermissions(value.newStatus)
        // Like Telegram: until when, or "now:" when only the end changed.
        var lines = [String]()
        let isChanged = wasBanned || old.permissions != new.permissions
        if case .chatMemberStatusRestricted(let restricted) = value.newStatus, restricted.restrictedUntilDate != 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(restricted.restrictedUntilDate))
                .formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
            lines.append(String(localized: isChanged
                    ? .recentActionRestrictedUntil(date)
                    : .recentActionRestrictedNow(date)))
        } else {
            let forever = String(localized: .recentActionRestrictedForever)
            lines.append(isChanged ? forever : String(localized: .recentActionRestrictedNow(forever)))
        }
        if wasBanned {
            lines.append(String(localized: .recentActionRightAdded(String(localized: .recentActionRightReadMessages))))
        }
        lines += Self.permissionChanges(
            from: old.permissions,
            to: new.permissions,
            wasBanned: wasBanned,
            forMember: true,
        )
        let summary = String(localized: new.isRestricted
            ? .recentActionRestrictionsChanged(actor, member)
            : .recentActionRestrictionsRemoved(actor, member))
        return Description(summary: summary, detail: lines.isEmpty ? nil : lines.joined(separator: "\n"))
    }

    /// The message an entry is about, for its menu: its text and who sent it.
    private func attach(_ message: Message, to entry: inout TelegramChatEventEntry) async {
        entry.messageId = message.id
        entry.messageText = Self.copyableText(message.content)
        if case .messageSenderUser(let user) = message.senderId {
            entry.messageSenderUserId = user.userId
        }
        entry.messageSenderName = await name(of: message.senderId)
    }

    /// An invite link an entry is about, which it opens like Telegram.
    private func attach(_ link: ChatInviteLink, to entry: inout TelegramChatEventEntry) {
        entry.url = URL(string: link.inviteLink)
        entry.isPrimaryInviteLink = link.isPrimary
        entry.inviteLinkCreatorUserId = link.creatorUserId
    }

    /// A member's name, with their @username like Telegram, remembered as what the entry is about.
    private func mention(
        _ userId: Int64,
        withUsername: Bool = true,
        in entry: inout TelegramChatEventEntry,
    ) async -> String {
        let name = await userName(userId)
        entry.memberUserId = userId
        entry.memberName = name
        if withUsername, let username = usernames[userId] {
            return String(localized: .recentActionNameWithUsername(name, "@\(username)"))
        }
        return name
    }

    /// A custom emoji as text: the standard emoji Telegram pairs with it, said to be custom.
    private func customEmojiText(_ id: TdInt64) async -> String {
        if customEmojis[id] == nil,
           let sticker = try? await service.getCustomEmojiStickers(customEmojiIds: [id]).stickers.first
        {
            customEmojis[id] = sticker.emoji
        }
        guard let emoji = customEmojis[id] else {
            return String(localized: .reactionCustomEmoji)
        }
        return String(localized: .recentActionCustomEmoji(emoji))
    }

    private func antiSpamBotUserId() async -> Int64? {
        if let cachedAntiSpamBotUserId {
            return cachedAntiSpamBotUserId
        }
        guard case .optionValueInteger(let value) = try? await service.getOption(name: "anti_spam_bot_user_id")
        else { return nil }
        cachedAntiSpamBotUserId = value.value.rawValue
        return cachedAntiSpamBotUserId
    }

    private func reactions(_ reactions: ChatAvailableReactions, actor: String) async -> String {
        switch reactions {
        case .chatAvailableReactionsAll:
            return String(localized: .recentActionReactionsAll(actor))
        case .chatAvailableReactionsSome(let some) where some.reactions.isEmpty:
            return String(localized: .recentActionReactionsOff(actor))
        case .chatAvailableReactionsSome(let some):
            // Like Telegram: run together, without the paid star.
            var list = ""
            for reaction in some.reactions {
                switch reaction {
                case .reactionTypeEmoji(let emoji): list += emoji.emoji
                case .reactionTypeCustomEmoji(let custom): await list += customEmojiText(custom.customEmojiId)
                case .reactionTypePaid: break
                }
            }
            return String(localized: .recentActionReactionsChanged(actor, list))
        }
    }

    private func linkedChat(_ value: ChatEventLinkedChatChanged, actor: String) async -> String {
        if value.newLinkedChatId != 0 {
            let title = await chatTitle(value.newLinkedChatId)
            return String(localized: isChannel
                ? .recentActionDiscussionGroupLinked(actor, title)
                : .recentActionChannelLinked(actor, title))
        }
        let title = await chatTitle(value.oldLinkedChatId)
        return String(localized: isChannel
            ? .recentActionDiscussionGroupUnlinked(actor, title)
            : .recentActionChannelUnlinked(actor, title))
    }

    private func username(new: String, old: String, actor: String) -> Description {
        let previous = old.isEmpty
            ? nil
            : String(localized: .recentActionPreviousLink(telegramPublicLink(username: old)))
        // Like Telegram, a removed link reads "Empty".
        return Description(
            summary: String(localized: isChannel
                ? .recentActionChannelLinkChanged(actor)
                : .recentActionGroupLinkChanged(actor)),
            detail: new.isEmpty ? String(localized: .recentActionEmptyLink) : telegramPublicLink(username: new),
            previous: previous,
        )
    }

    private func name(of sender: MessageSender) async -> String {
        switch sender {
        case .messageSenderUser(let user): await userName(user.userId)
        case .messageSenderChat(let chat): await chatTitle(chat.chatId)
        }
    }

    private func userName(_ userId: Int64) async -> String {
        if let cached = userNames[userId] {
            return cached
        }
        guard let user = try? await service.getUser(userId: userId) else {
            return String(localized: .commonUnknown)
        }
        let name = telegramUserDisplayName(user)
        userNames[userId] = name
        if let username = user.usernames?.activeUsernames.first {
            usernames[userId] = username
        }
        return name
    }

    private func chatTitle(_ chatId: Int64) async -> String {
        if let cached = chatTitles[chatId] {
            return cached
        }
        guard let chat = try? await service.getChat(chatId: chatId) else {
            return String(localized: .commonUnknown)
        }
        chatTitles[chatId] = chat.title
        return chat.title
    }
}
