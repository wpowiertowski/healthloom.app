// PacedRefreshTests.swift
//
// WP-187: how often the Data tab reads its rows again while a sync runs.

import Foundation
import Testing
@testable import HealthLoom

@MainActor
@Suite("Paced refresh")
struct PacedRefreshTests {
    /// A clock that moves only when a refresh or a wait takes time.
    private final class World {
        private let start = ContinuousClock.now
        private(set) var elapsed = 0
        /// The waits asked for, in seconds.
        private(set) var waits: [Int] = []
        /// When each refresh began.
        var refreshes: [Int] = []
        /// What happens during each wait instead of it running out: how many
        /// seconds pass, and a change or none.
        var duringWaits: [(after: Int, change: (PacedRefresh) -> Void)] = []
        private(set) var paced: PacedRefresh!

        init() {
            paced = PacedRefresh(now: { [unowned self] in start + .seconds(elapsed) }, sleep: { [unowned self] duration in
                let seconds = Int(duration.components.seconds)
                waits.append(seconds)
                if duringWaits.isEmpty {
                    elapsed += seconds
                } else {
                    let event = duringWaits.removeFirst()
                    elapsed += event.after
                    event.change(paced)
                }
            })
        }

        func pass(_ seconds: Int) { elapsed += seconds }

        /// Runs until `count` refreshes have begun; `refresh` gets the
        /// number of each.
        func run(refreshes count: Int, _ refresh: @escaping (Int) -> Bool) async {
            let task = Task {
                await paced.run { [self] in
                    refreshes.append(elapsed)
                    if refreshes.count == count { withUnsafeCurrentTask { $0?.cancel() } }
                    return refresh(refreshes.count)
                }
            }
            await task.value
        }
    }

    // catches: saves closer together than a refresh takes putting it off for
    // as long as they come, or a refresh after every one of them.
    @Test func savesDuringEveryRefreshNeitherStopNorMultiplyIt() async {
        let world = World()
        await world.run(refreshes: 4) { _ in
            world.pass(3)
            world.paced.changed(urgently: false)
            return true
        }
        #expect(world.refreshes == [0, 13, 26, 39])
    }

    // catches: each save starting the wait over.
    @Test func aSaveDuringTheWaitLeavesItsEndWhereItWas() async {
        let world = World()
        let save: (PacedRefresh) -> Void = { $0.changed(urgently: false) }
        world.duringWaits = [(after: 4, change: save), (after: 5, change: save), (after: 1, change: save)]
        await world.run(refreshes: 2) { _ in
            world.paced.changed(urgently: false)
            return true
        }
        #expect(world.waits == [10, 6, 1])
        #expect(world.refreshes == [0, 10])
    }

    // catches: the numbers of a sync that has ended shown late -- also when
    // it was too short for a refresh to land while it ran.
    @Test func syncNowStartingOrEndingDoesNotWait() async {
        let duringARefresh = World()
        await duringARefresh.run(refreshes: 2) { _ in
            duringARefresh.pass(2)
            duringARefresh.paced.changed(urgently: true)
            return true
        }
        #expect(duringARefresh.refreshes == [0, 2])

        let duringTheWait = World()
        duringTheWait.duringWaits = [(after: 4, change: { $0.changed(urgently: true) })]
        await duringTheWait.run(refreshes: 2) { _ in
            duringTheWait.paced.changed(urgently: false)
            return true
        }
        #expect(duringTheWait.refreshes == [0, 4])
    }

    // catches: refreshes with nothing to show, and a change after a quiet
    // while that waits for no reason.
    @Test func itRestsUntilSomethingChanges() async {
        let world = World()
        world.duringWaits = [(after: 600, change: { $0.changed(urgently: false) })]
        await world.run(refreshes: 2) { _ in true }
        #expect(world.waits == [3600])
        #expect(world.refreshes == [0, 600])
    }

    // catches: a refresh the phone's lock refused never made up for.
    @Test func aRefreshThatCouldNotReadIsTriedAgain() async {
        let world = World()
        await world.run(refreshes: 3) { $0 == 3 }
        #expect(world.refreshes == [0, 10, 20])
    }

    // catches: a change that doesn't wake the real wait, and a tab that is
    // left keeping its loop.
    @Test(.timeLimit(.minutes(1))) func aChangeWakesItAndLeavingEndsIt() async {
        let paced = PacedRefresh()
        let (stream, refreshed) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            await paced.run {
                refreshed.yield()
                return true
            }
        }
        var refreshes = stream.makeAsyncIterator()
        await refreshes.next()
        // Let it reach the hour-long wait before the change.
        while !paced.isWaiting { await Task.yield() }
        paced.changed(urgently: true)
        await refreshes.next()
        while !paced.isWaiting { await Task.yield() }
        task.cancel()
        await task.value
    }
}
