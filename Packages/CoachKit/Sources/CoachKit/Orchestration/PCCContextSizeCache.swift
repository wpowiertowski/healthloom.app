// PCCContextSizeCache.swift
//
// WP-138: the Apple cloud model's context window, read once.
// `PrivateCloudComputeLanguageModel.contextSize` is async and asks Apple,
// while the turn budget (`ModelCatalog.tokenBudget(for:)`) is synchronous.
// So the read is prepared ahead: `prepare()` starts it (once) and waits for
// it, at most `readTimeLimit`, BEFORE a turn's consent and quota checks
// (`ModelCatalog.prepareBudget(for:)`), and the budget then reads the known
// value synchronously. Nothing waits between those checks and the request
// to Apple, so consent withdrawn mid-turn still stops the turn (review
// round 2, F10), and a read that never answers costs a turn at most the
// time limit, never a hung chat (F11). A read that runs over keeps going
// and a later turn picks up its value; until it answers, later turns don't
// wait for it again (round 3, F16). A read that fails is asked again on the
// next turn.

import Foundation
import os

@MainActor
final class PCCContextSizeCache {
    /// How long a turn waits for the window before using Apple's quoted
    /// figure. The read itself keeps going.
    static let readTimeLimit: Duration = .seconds(3)

    private static let logger = Logger(subsystem: "app.healthloom", category: "ModelCatalog")

    private let read: @Sendable () async -> Int?
    private let wait: @Sendable (Duration) async -> Void
    private var reading: Task<Void, Never>?
    /// Which read `reading` is, so a wait that ran out is charged to the
    /// read it waited for, not to one started since.
    private var readNumber = 0
    /// Whether the read in flight already cost a turn the whole time limit.
    private var readOverran = false

    /// The window, once a read has answered; nil before, or after a read
    /// that failed (then the next `prepare()` asks again).
    private(set) var contextSize: Int?

    /// `read` and `wait` are the I/O seams (Apple's model, the clock):
    /// tests script the answers and hold or release the time limit.
    init(
        read: @escaping @Sendable () async -> Int?,
        wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.read = read
        self.wait = wait
    }

    /// Starts the read if none is known or in flight, then waits until it
    /// answers or `readTimeLimit` passes, whichever is first. A read that
    /// already ran out one turn's wait isn't waited for again (round 3,
    /// F16): with Apple not answering, every turn would pay the limit.
    func prepare() async {
        if contextSize != nil { return }
        if reading != nil, readOverran { return }
        let reading = self.reading ?? startRead()
        let number = readNumber
        let limit = Self.readTimeLimit
        let wait = self.wait
        let answered = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce(continuation)
            let timer = Task {
                await wait(limit)
                once.resume(false)
            }
            Task {
                await reading.value
                timer.cancel()
                once.resume(true)
            }
        }
        guard !answered, number == readNumber, self.reading != nil, !readOverran else { return }
        readOverran = true
        Self.logger.notice("Apple cloud context window: no answer within \(String(describing: limit), privacy: .public); turns use the quoted window until it lands")
    }

    /// The read stores its own answer, so one that outlives a turn's wait
    /// still lands for the next turn.
    private func startRead() -> Task<Void, Never> {
        readNumber += 1
        readOverran = false
        let task = Task { [read] in
            let size = await read()
            self.contextSize = size
            self.reading = nil
            self.readOverran = false
        }
        reading = task
        return task
    }
}

/// Resumes a continuation once, whichever of its racers is first.
private nonisolated final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(_ answered: Bool) {
        let pending: CheckedContinuation<Bool, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: answered)
    }
}
