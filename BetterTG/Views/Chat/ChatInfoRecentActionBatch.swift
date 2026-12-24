// ChatInfoRecentActionBatch.swift

import SwiftUI

/// Messages one admin deleted together, like Telegram: a line saying how many and whose, then
/// the messages. From four on, only the latest shows, and the line offers show all or hide all.
struct ChatInfoRecentActionBatch: View {
    // MARK: Internal

    let row: TelegramChatEventRow
    let handlers: ChatInfoRecentActionHandlers

    var body: some View {
        if isFoldable {
            Button {
                isExpanded.toggle()
            } label: {
                Text(.recentActionManyDeletedMore(
                    row.batchSummary ?? "",
                    String(localized: isExpanded ? .recentActionHideAll : .recentActionShowAll),
                ))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            Text(row.batchSummary ?? "")
        }
        ForEach(isFoldable && !isExpanded ? Array(row.entries.prefix(1)) : row.entries) { entry in
            ChatInfoRecentActionRow(entry: entry, showsSummary: false, handlers: handlers)
        }
    }

    // MARK: Private

    @State private var isExpanded = false

    private var isFoldable: Bool {
        row.entries.count >= TelegramChatEventRow.foldedBatchSize
    }
}
