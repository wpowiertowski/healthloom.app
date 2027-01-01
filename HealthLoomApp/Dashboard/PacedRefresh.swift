// PacedRefresh.swift
//
// WP-187: when the Data tab reads its rows again. A sync or an import saves
// every few seconds, and each save cancelled the read under way and began a
// new one: all rows' 30 days, read again and again, and with saves closer
// together than a read takes nothing shown until they stopped.

import Foundation

/// Runs a refresh whenever something has changed, one at a time and at most
/// once per `interval`. A change during a refresh never interrupts it: the
/// refresh lands, and the change gets its own after the interval. Leaving
/// the tab does; its Apple Health queries can't be stopped, so a tab opened
/// again at once reads beside the last of them.
@MainActor
final class PacedRefresh {
    /// From the end of one refresh to the start of the next.
    static let interval: Duration = .seconds(10)

    private let now: () -> ContinuousClock.Instant
    private let sleep: @MainActor (Duration) async -> Void
    /// Something changed since the last refresh began.
    private var isDue = false
    /// ... and it isn't to wait.
    private var isUrgent = false
    private var lastEnd: ContinuousClock.Instant?
    private var wait: Task<Void, Never>?
    /// Which `run` the state above belongs to: one that was cancelled during
    /// its refresh may end after the next has begun.
    private var current = 0
    /// For tests: the loop is at rest, or waiting for its turn.
    var isWaiting: Bool { wait != nil }

    /// The clock and the sleep are injected for tests.
    init(
        now: @escaping () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// Something the refresh reads has changed. `urgently` doesn't wait for
    /// the interval.
    func changed(urgently: Bool) {
        isDue = true
        if urgently { isUrgent = true }
        wait?.cancel()
    }

    /// Refreshes at once, then after every change, until cancelled. `refresh`
    /// returns false when it couldn't read; it is tried again after the
    /// interval.
    func run(_ refresh: () async -> Bool) async {
        current += 1
        let own = current
        isDue = true
        isUrgent = true
        while !Task.isCancelled, own == current {
            guard isDue else {
                // Nothing to do until `changed` ends the wait.
                await waitFor(.seconds(3600))
                continue
            }
            if !isUrgent, let lastEnd {
                let rest = Self.interval - lastEnd.duration(to: now())
                if rest > .zero {
                    await waitFor(rest)
                    continue
                }
            }
            isDue = false
            isUrgent = false
            let hasRead = await refresh()
            guard own == current else { return }
            if !hasRead { isDue = true }
            lastEnd = now()
        }
    }

    /// A wait `changed` can end, or the cancellation of `run`.
    private func waitFor(_ duration: Duration) async {
        let wait = Task { [sleep] in await sleep(duration) }
        self.wait = wait
        await withTaskCancellationHandler {
            await wait.value
        } onCancel: {
            wait.cancel()
        }
        if self.wait == wait { self.wait = nil }
    }
}
