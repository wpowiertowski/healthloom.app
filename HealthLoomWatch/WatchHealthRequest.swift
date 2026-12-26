// WatchHealthRequest.swift
//
// WP-169: what the watch app asks Apple Health for. The iPhone app and the
// watch app share one set of answers, and answering a request that asks to
// only read a type turns a write allowed earlier to "not allowed" (WP-122:
// the sheet that came back after every build). So the watch asks about each
// of its types in exactly the directions the iPhone's one request does,
// whether or not it needs both. Then whoever is asked first settles it for
// both apps. HealthLoomTests compiles this file to hold it to that.

import HealthKit

nonisolated enum WatchHealthRequest {
    private static let recorded: Set<HKSampleType> = [
        .workoutType(), HKSeriesType.workoutRoute(),
        HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceSwimming),
    ]
    static let share = recorded
    static let read: Set<HKSampleType> = recorded.union([
        HKQuantityType(.runningSpeed), HKQuantityType(.runningPower),
        HKQuantityType(.runningStrideLength), HKQuantityType(.swimmingStrokeCount),
    ])
}
