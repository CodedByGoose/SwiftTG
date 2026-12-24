// TelegramChatEventLogStore.swift

import Foundation
import Observation
@preconcurrency import TDLibKit

/// A group or channel's recent actions from the last 48 hours, newest first, loaded a page at a
/// time for the Recent Actions screen.
@MainActor @Observable final class TelegramChatEventLogStore {
    // MARK: Lifecycle

    init(chatId: Int64, isChannel: Bool, service: any TelegramService) {
        self.chatId = chatId
        self.service = service
        self.formatter = TelegramChatEventFormatter(isChannel: isChannel, service: service)
    }

    // MARK: Internal

    /// Nil until the first page loads.
    private(set) var entries: [TelegramChatEventEntry]?
    private(set) var hasMore = false
    private(set) var currentUserId: Int64?
    /// The owner and admins the user can't ban, as Telegram checks before offering Restrict and Ban.
    private(set) var unbannableUserIds = Set<Int64>()

    /// The entries as Telegram shows them, with deletions batched.
    var rows: [TelegramChatEventRow]? {
        entries.map(TelegramChatEventRow.rows)
    }

    /// Starts again from the newest action with a new search or filter.
    func load(query: String, filter: TelegramChatEventFilter) async throws {
        generation += 1
        if currentUserId == nil {
            currentUserId = try? await service.getMe().id
            await loadPermissions()
        }
        self.query = query
        self.filter = filter
        let page = try await fetchPage(from: 0)
        guard !Task.isCancelled else { return }
        entries = page.entries
        hasMore = page.hasMore
    }

    /// Loads the next page. A failure stops paging, as there's nothing to show for it.
    func loadMore() async {
        guard hasMore, let last = entries?.last else { return }
        let started = generation
        let page = try? await fetchPage(from: last.id)
        // A new search or filter started meanwhile, so this page belongs to the old one.
        guard started == generation else { return }
        entries?.append(contentsOf: page?.entries ?? [])
        hasMore = page?.hasMore ?? false
    }

    /// Removes someone from the group, like Ban in Telegram's menu on a logged message. Returns
    /// their restrictions before, which Undo puts back.
    func ban(userId: Int64) async throws -> ChatMemberStatus? {
        let memberId = MessageSender.messageSenderUser(MessageSenderUser(userId: userId))
        let previous = try? await service.getChatMember(chatId: chatId, memberId: memberId).status
        _ = try await service.setChatMemberStatus(
            chatId: chatId,
            memberId: memberId,
            status: .chatMemberStatusBanned(ChatMemberStatusBanned(bannedUntilDate: 0)),
        )
        return previous
    }

    /// Like Telegram's Undo after Ban: their restrictions as they were, otherwise unbanned. They
    /// aren't added back.
    func undoBan(userId: Int64, previous: ChatMemberStatus?) async throws {
        let status: ChatMemberStatus =
            if case .chatMemberStatusRestricted = previous, let previous {
                previous
            } else {
                .chatMemberStatusLeft
            }
        _ = try await service.setChatMemberStatus(
            chatId: chatId,
            memberId: .messageSenderUser(MessageSenderUser(userId: userId)),
            status: status,
        )
    }

    /// Revokes an invite link from an entry, like Telegram's sheet for the permanent link.
    func revokeInviteLink(_ link: String) async throws {
        _ = try await service.revokeChatInviteLink(chatId: chatId, inviteLink: link)
        try await load(query: query, filter: filter)
    }

    /// Tells Telegram its anti-spam deleted a message by mistake.
    func reportFalsePositive(messageId: Int64) async throws {
        guard case .chatTypeSupergroup(let type) = try await service.getChat(chatId: chatId).type else { return }
        _ = try await service.reportSupergroupAntiSpamFalsePositive(
            messageId: messageId,
            supergroupId: type.supergroupId,
        )
    }

    /// The group or channel's admins, for the filter.
    func administrators() async throws -> [TelegramChatEventAdmin] {
        guard case .chatTypeSupergroup(let type) = try await service.getChat(chatId: chatId).type else { return [] }
        let members = try await service.getSupergroupMembers(
            filter: .supergroupMembersFilterAdministrators,
            limit: 200,
            offset: 0,
            supergroupId: type.supergroupId,
        )
        var admins = [TelegramChatEventAdmin]()
        for member in members.members {
            guard case .messageSenderUser(let sender) = member.memberId,
                  let user = try? await service.getUser(userId: sender.userId) else { continue }
            admins.append(TelegramChatEventAdmin(id: user.id, name: telegramUserDisplayName(user)))
        }
        return admins
    }

    // MARK: Private

    /// TDLib's most per request.
    private static let pageSize = 100

    private let chatId: Int64
    private let service: any TelegramService
    private let formatter: TelegramChatEventFormatter
    private var query = ""
    private var filter = TelegramChatEventFilter()
    private var generation = 0

    /// Like Telegram: the owner can't be banned, nor an admin the user didn't promote.
    private func loadPermissions() async {
        guard case .chatTypeSupergroup(let type) = try? await service.getChat(chatId: chatId).type,
              let admins = try? await service.getSupergroupMembers(
                  filter: .supergroupMembersFilterAdministrators,
                  limit: 200,
                  offset: 0,
                  supergroupId: type.supergroupId,
              )
        else { return }
        for member in admins.members {
            guard case .messageSenderUser(let user) = member.memberId else { continue }
            switch member.status {
            case .chatMemberStatusCreator:
                unbannableUserIds.insert(user.userId)
            case .chatMemberStatusAdministrator(let admin) where !admin.canBeEdited:
                unbannableUserIds.insert(user.userId)
            default:
                break
            }
        }
    }

    private func fetchPage(from eventId: Int64) async throws -> (entries: [TelegramChatEventEntry], hasMore: Bool) {
        let events = try await service.getChatEventLog(
            chatId: chatId,
            filters: filter.chatEventLogFilters,
            fromEventId: TdInt64(rawValue: eventId),
            limit: Self.pageSize,
            query: query,
            userIds: filter.userIds,
        )
        var page = [TelegramChatEventEntry]()
        for event in events.events {
            if let entry = await formatter.entry(event) {
                page.append(entry)
            }
        }
        // Like Telegram, keep asking until a page comes back empty, as one can be short of the limit.
        return (page, !events.events.isEmpty)
    }
}
