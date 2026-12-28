// PhoneLink.swift
//
// WP-156 (architecture.md D19): takes what the iPhone sends -- units and the
// coach's run goals. The system keeps the latest across launches
// (`receivedApplicationContext`), so nothing is stored here and a run away
// from the iPhone still has its goals.

import CoreModel
import Foundation
import os
import WatchConnectivity

@MainActor
final class PhoneLink: NSObject {
    nonisolated private static let log = Logger(subsystem: "app.healthloom", category: "phone-link")
    private let receive: @MainActor (WatchSettings) -> Void

    init(receive: @escaping @MainActor (WatchSettings) -> Void) {
        self.receive = receive
    }

    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// What an earlier launch couldn't send.
    nonisolated private static func sendWaitingTraces() { send(MotionTraceFolder.unsent) }

    /// Every motion recording still on the watch, sent or not.
    nonisolated static func sendAllTraces() { send(MotionTraceFolder.all) }

    /// The system sends them when it can, also after the app is gone. Before
    /// the session is active they wait for it (`sendWaitingTraces`).
    nonisolated static func send(_ traces: [URL]) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let underWay = Set(session.outstandingFileTransfers.map(\.file.fileURL.lastPathComponent))
        for trace in traces where !underWay.contains(trace.lastPathComponent) { session.transferFile(trace, metadata: nil) }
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
        Self.sendWaitingTraces()
    }

    /// A failed one waits for the next launch.
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?) {
        if let error {
            Self.log.error("motion recording not sent: \(error, privacy: .private)")
            return
        }
        MotionTraceFolder.markSent(named: fileTransfer.file.fileURL.lastPathComponent)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        take(applicationContext)
    }
}
