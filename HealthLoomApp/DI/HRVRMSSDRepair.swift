// HRVRMSSDRepair.swift
//
// WP-95: HRV moved from Apple Health's SDNN type to iOS 27's RMSSD type.
// Every HRV sample earlier builds wrote sits on the SDNN type -- Fitbit's
// RMSSD under the SDNN name, mostly -- so this deletes HealthLoom's own SDNN
// samples and restarts HRV's history import, which writes the past nights
// again, to the RMSSD type. Other apps' and the watch's SDNN are untouched
// (the delete is by source). Once per install (`OneTimeTask`).

import Foundation
import HealthKit

enum HRVRMSSDRepair {
    static let defaultsKey = "com.healthloom.repair.hrvToRMSSD"

    /// The type HealthLoom wrote HRV to before WP-95.
    static let retiredType = HKQuantityType(.heartRateVariabilitySDNN)

    /// Whether HealthLoom's SDNN samples can be deleted under the SDNN
    /// share `status`. Only a grant can delete. Never asked means HealthLoom
    /// never wrote any. A revoked grant can't delete them, and retrying
    /// would hold back the history restart for good; Disconnect & wipe
    /// still tries the type and reports it.
    static func canDelete(under status: HKAuthorizationStatus) -> Bool {
        status == .sharingAuthorized
    }

    static func runIfNeeded(
        defaults: UserDefaults = .standard,
        retiredTypeStatus: () -> HKAuthorizationStatus,
        deleteOwnSamples: () async throws -> Int,
        restartHistory: () async throws -> Void
    ) async {
        await OneTimeTask.runIfNeeded(key: defaultsKey, defaults: defaults) {
            let status = retiredTypeStatus()
            let deleted = canDelete(under: status) ? try await deleteOwnSamples() : 0
            try await restartHistory()
            return "\(deleted) SDNN samples deleted (share status \(status.rawValue)), HRV history restarted"
        }
    }
}
