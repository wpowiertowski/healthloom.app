// WatchLink.swift
//
// WP-156 (architecture.md D19): sends the watch app what only the iPhone
// knows -- the units and the coach's run goals. The application context
// holds just the latest, and the system delivers it when the watch next
// wakes, so there is no queue and no retry here.

import CoreModel
import Foundation
import os
import WatchConnectivity

@MainActor
final class WatchLink: NSObject {
    nonisolated private static let log = Logger(subsystem: "app.healthloom", category: "watch-link")

    private let settings: @MainActor () -> WatchSettings
    private var updates: Task<Void, Never>?

    /// `settings` reads observable state: a change to it is sent.
    init(settings: @escaping @MainActor () -> WatchSettings) {
        self.settings = settings
    }

    func start() {
        guard WCSession.isSupported(), updates == nil else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        updates = Task { [settings] in
            for await latest in Observations({ settings() }) { Self.send(latest) }
        }
    }

    /// Before the session is active, or with no watch app to receive it,
    /// there is nothing to do: activation and a new watch app send again.
    private static func send(_ settings: WatchSettings) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        do {
            try session.updateApplicationContext(try settings.applicationContext())
        } catch {
            log.error("watch settings not sent: \(error, privacy: .private)")
        }
    }

    private func sendCurrent() { Self.send(settings()) }
}

// WatchConnectivity calls its delegate on a queue of its own.
extension WatchLink: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        Task { @MainActor in sendCurrent() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in sendCurrent() }
    }

    /// A kite session's motion recording, moved in before this returns.
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        do {
            try MotionTraceStore().keep(file.fileURL)
        } catch {
            Self.log.error("motion recording not kept: \(error, privacy: .private)")
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The wearer switched watches: connect to the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
