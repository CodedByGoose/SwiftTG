// ToastModifier.swift

import SwiftUI

// MARK: - ToastModifier

/// Telegram's short confirmation at the bottom of the screen, such as "Invite link copied to
/// clipboard". VoiceOver reads it out, as it can't see it appear. With an action, like Telegram's
/// Undo, it stays a little longer and VoiceOver can reach the button.
struct ToastModifier: ViewModifier {
    // MARK: Internal

    @Binding var message: String?
    @Binding var action: ToastAction?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message {
                    HStack {
                        Text(message)
                            .accessibilityHidden(true)
                        if let action = currentAction {
                            Button(action.title) {
                                self.message = nil
                                self.action = nil
                                action.perform()
                            }
                            .bold()
                        }
                    }
                    .font(.subheadline)
                    .padding()
                    .background(.regularMaterial, in: .capsule)
                    .padding()
                    .transition(.opacity)
                }
            }
            .animation(.default, value: message)
            .task(id: message) { await show() }
    }

    // MARK: Private

    /// How long Telegram keeps its toasts up, and those with Undo.
    private static let duration = Duration.seconds(3)
    private static let actionDuration = Duration.seconds(5)

    /// The action, only for the message it came with, so a later toast doesn't offer it.
    private var currentAction: ToastAction? {
        action?.message == message ? action : nil
    }

    private func show() async {
        guard let message else { return }
        AccessibilityNotification.Announcement(message).post()
        try? await Task.sleep(for: currentAction == nil ? Self.duration : Self.actionDuration)
        guard !Task.isCancelled else { return }
        self.message = nil
        action = nil
    }
}

// MARK: - ToastAction

/// A button on a toast, like Telegram's Undo, for the toast showing `message`.
struct ToastAction {
    let title: LocalizedStringResource
    let message: String
    let perform: () -> Void
}

extension View {
    /// Shows `message` briefly, then clears it.
    func toast(_ message: Binding<String?>) -> some View {
        modifier(ToastModifier(message: message, action: .constant(nil)))
    }

    /// Shows `message` with `action`'s button, then clears both.
    func toast(_ message: Binding<String?>, action: Binding<ToastAction?>) -> some View {
        modifier(ToastModifier(message: message, action: action))
    }
}
