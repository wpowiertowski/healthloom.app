// PrivacyCover.swift
//
// WP-179: iOS keeps a picture of an app's last screen for the app switcher,
// and stores it. Health numbers don't belong in it, so a plain window covers
// everything, sheets too, from the moment the app is in the background until
// it comes back. UIKit's own notifications, not SwiftUI's scene phase: the
// picture is taken as soon as they return.

import SwiftUI
import UIKit

final class PrivacyCover: NSObject {
    static let shared = PrivacyCover()

    private var windows: [ObjectIdentifier: UIWindow] = [:]

    func start(center: NotificationCenter = .default) {
        center.addObserver(self, selector: #selector(cover), name: UIScene.didEnterBackgroundNotification, object: nil)
        // Also when it connects: a background refresh can start the app with
        // its scene in the background from the first.
        center.addObserver(self, selector: #selector(cover), name: UIScene.willConnectNotification, object: nil)
        center.addObserver(self, selector: #selector(uncover), name: UIScene.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(uncover), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(uncover), name: UIScene.didDisconnectNotification, object: nil)
    }

    @objc private func cover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene, windows[ObjectIdentifier(scene)] == nil else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let plain = UIViewController()
        plain.view.backgroundColor = UIColor(Theme.canvas)
        window.rootViewController = plain
        window.isHidden = false
        window.layoutIfNeeded()
        windows[ObjectIdentifier(scene)] = window
    }

    @objc private func uncover(_ notification: Notification) {
        guard let scene = notification.object as? UIScene else { return }
        windows.removeValue(forKey: ObjectIdentifier(scene))?.isHidden = true
    }
}
