// BoundedWait.swift
//
// Waits for something that may never happen: a permission question nobody
// answers, a write HealthKit never finishes. Nothing beside a workout may
// hold the workout up.

import Foundation

/// Returns once `condition` holds or `limit` has passed; true if it held.
@discardableResult
func wait(upTo limit: Duration, until condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return true
}

/// How long a permission question may hold back the start of a run.
let permissionLimit: Duration = .seconds(30)
