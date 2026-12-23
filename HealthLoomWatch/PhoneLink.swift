// PhoneLink.swift
//
// WP-156 (architecture.md D19): takes what the iPhone sends -- units and the
// coach's run goals. The system keeps the latest across launches
// (`receivedApplicationContext`), so nothing is stored here and a run away
// from the iPhone still has its goals.

import CoreModel
import WatchConnectivity

@MainActor
final class PhoneLink: NSObject {
    private let receive: @MainActor (WatchSettings) -> Void

    init(receive: @escaping @MainActor (WatchSettings) -> Void) {
        self.receive = receive
    }

    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Reads the message here, on WatchConnectivity's queue: the dictionary
    /// can't cross to the main actor, the settings in it can.
    nonisolated private func take(_ context: [String: Any]) {
        guard let settings = WatchSettings(applicationContext: context) else { return }
        Task { @MainActor in receive(settings) }
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        take(session.receivedApplicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        take(applicationContext)
    }
}
