// HRVRMSSDRepairTests.swift
//
// WP-95: HealthLoom's old SDNN-typed HRV samples deleted and HRV history
// restarted onto the RMSSD type -- once, in that order, and only marked
// done after both succeed.

import Foundation
import HealthKit
import Testing
@testable import HealthLoom

@Suite("HRV to RMSSD repair")
@MainActor
struct HRVRMSSDRepairTests {
    private struct Refused: Error {}

    // catches: deleting without a grant (an error every launch, holding the
    // history restart back for good), or skipping the delete with one.
    @Test func deletesOnlyWithAShareGrant() {
        #expect(HRVRMSSDRepair.canDelete(under: .sharingAuthorized))
        #expect(!HRVRMSSDRepair.canDelete(under: .notDetermined))
        #expect(!HRVRMSSDRepair.canDelete(under: .sharingDenied))
    }

    // catches: the old samples left beside the re-imported RMSSD, the
    // history restarted before the delete, the repair marked done when the
    // restart failed (past nights never reach the RMSSD type), or re-run on
    // every foreground.
    @Test func deletesThenRestartsUntilBothSucceedThenNeverAgain() async throws {
        let ephemeral = try EphemeralDefaults(prefix: "hrvrmssd")
        var steps: [String] = []
        var restartFails = true
        for _ in 0..<3 {
            await HRVRMSSDRepair.runIfNeeded(
                defaults: ephemeral.defaults,
                retiredTypeStatus: { .sharingAuthorized },
                deleteOwnSamples: { steps.append("delete"); return 4 },
                restartHistory: {
                    steps.append("restart")
                    if restartFails { restartFails = false; throw Refused() }
                }
            )
        }
        #expect(steps == ["delete", "restart", "delete", "restart"])
    }

    // catches: a revoked SDNN grant keeping the repair from ever finishing
    // -- the history would then never move to the RMSSD type.
    @Test func withoutAGrantItStillRestartsTheHistory() async throws {
        let ephemeral = try EphemeralDefaults(prefix: "hrvrmssd-denied")
        var deletes = 0
        var restarts = 0
        for _ in 0..<2 {
            await HRVRMSSDRepair.runIfNeeded(
                defaults: ephemeral.defaults,
                retiredTypeStatus: { .sharingDenied },
                deleteOwnSamples: { deletes += 1; return 0 },
                restartHistory: { restarts += 1 }
            )
        }
        #expect(deletes == 0)
        #expect(restarts == 1)
    }
}
