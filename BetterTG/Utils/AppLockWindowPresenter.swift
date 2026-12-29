// AppLockWindowPresenter.swift

import SwiftUI
import UIKit

// MARK: - AppLockWindowPresenter

/// Shows the app lock in a window of its own, so that it is the only thing on screen while it is
/// up, for VoiceOver and the other assistive technologies as well as visually.
///
/// The system's call UI is not part of the app, so incoming calls can be answered as usual.
@MainActor final class AppLockWindowPresenter: NSObject {
    // MARK: Internal

    static let shared = AppLockWindowPresenter()

    /// Call once at launch, before the first window appears.
    func start() {
        controller.onLockChange = { [weak self] in self?.update() }

        // UIKit's own notifications rather than SwiftUI's `scenePhase`: they arrive before the app
        // switcher snapshot is taken, and before the app's content is back on screen.
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(applicationDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(applicationWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil,
        )
        // Also how the lock gets into place at launch, when the app's first window appears.
        center.addObserver(
            self,
            selector: #selector(windowDidBecomeVisible),
            name: UIWindow.didBecomeVisibleNotification,
            object: nil,
        )
    }

    // MARK: Private

    private let controller = TelegramAppLockController.shared
    private var lockWindows = [UIWindow]()
    /// Only the windows hidden here, so that unlocking restores exactly those.
    private let hiddenWindows = NSHashTable<UIWindow>.weakObjects()
    /// Ask once each time the app is opened. The prompt makes the app inactive and then active
    /// again, so asking on every activation would bring it straight back after a Cancel.
    private var asksOnNextActivation = true

    private var windowScenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    }

    @objc private func applicationDidEnterBackground() {
        controller.cancelAuthentication()
        controller.noteDidEnterBackground()
        controller.lockIfAutoLockIsImmediate()
    }

    @objc private func applicationWillEnterForeground() {
        controller.noteWillEnterForeground()
        asksOnNextActivation = true
    }

    @objc private func applicationDidBecomeActive() {
        guard controller.isLocked else { return }
        update()
        for window in lockWindows where !window.isKeyWindow {
            window.makeKey()
        }
        UIAccessibility.post(notification: .screenChanged, argument: lockWindows.first?.rootViewController?.view)

        guard asksOnNextActivation else { return }
        asksOnNextActivation = false
        Task { await controller.authenticate() }
    }

    @objc private func windowDidBecomeVisible() {
        guard controller.isLocked else { return }
        update()
    }

    private func update() {
        guard controller.isLocked else {
            removeLockWindows()
            return
        }
        lockWindows.removeAll { $0.windowScene == nil }
        for scene in windowScenes where !lockWindows.contains(where: { $0.windowScene === scene }) {
            showLockWindow(in: scene)
        }
        hideContentFromAccessibility()
    }

    private func showLockWindow(in scene: UIWindowScene) {
        for window in scene.windows {
            window.endEditing(true)
        }

        let lockWindow = UIWindow(windowScene: scene)
        lockWindow.rootViewController = UIHostingController(rootView: AppLockScreen())
        lockWindow.windowLevel = .alert + 1
        lockWindow.accessibilityViewIsModal = true
        // Before showing it: that posts `didBecomeVisibleNotification`, which leads back here.
        lockWindows.append(lockWindow)
        lockWindow.makeKeyAndVisible()
        lockWindow.layoutIfNeeded()
    }

    private func hideContentFromAccessibility() {
        for window in windowScenes.flatMap(\.windows)
            where !lockWindows.contains(window) && !window.accessibilityElementsHidden
        {
            window.accessibilityElementsHidden = true
            hiddenWindows.add(window)
        }
    }

    private func removeLockWindows() {
        guard !lockWindows.isEmpty else { return }

        for window in hiddenWindows.allObjects {
            window.accessibilityElementsHidden = false
        }
        hiddenWindows.removeAllObjects()

        let removedWindows = lockWindows
        lockWindows.removeAll()
        for lockWindow in removedWindows {
            let scene = lockWindow.windowScene
            lockWindow.isHidden = true
            lockWindow.windowScene = nil
            scene?.windows.first { !$0.isHidden && $0.windowLevel == .normal }?.makeKey()
        }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }
}

// MARK: - AppLockScreen

/// The shared lock view, plus the two call controls that have to stay in reach during a call.
private struct AppLockScreen: View {
    // MARK: Internal

    var body: some View {
        TelegramAppLockView(controller: .shared, authenticatesOnAppear: false)
            .safeAreaInset(edge: .bottom) {
                if callSession.shouldShowCallView || callSession.shouldShowMinimizedCallBar {
                    HStack(spacing: 24) {
                        Button(action: callSession.toggleMute) {
                            Text(callSession.isMuted ? .callBarUnmute : .callBarMute)
                        }
                        Button(role: .destructive, action: callSession.end) {
                            Text(.callBarEndCall)
                        }
                    }
                    .buttonStyle(.bordered)
                    .padding()
                }
            }
            .telegramAppearance()
    }

    // MARK: Private

    @State private var callSession = TelegramCallSession.shared
}
