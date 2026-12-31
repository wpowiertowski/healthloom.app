// swift-tools-version: 6.4
// WorkoutCore
//
// WP-155 (architecture.md D19): the Apple Watch app's workout logic -- the
// sports, the phases of a workout, its clock and its copy -- with no
// HealthKit in it. `HealthLoomWatch` supplies the recorder and the screens.
// macOS is the host `swift test` runs on, as for every other package.

import PackageDescription

let package = Package(
    name: "WorkoutCore",
    platforms: [.watchOS("27.0"), .macOS("26.0")],
    products: [
        .library(name: "WorkoutCore", targets: ["WorkoutCore"]),
    ],
    dependencies: [
        .package(path: "../CoreModel"),
    ],
    targets: [
        .target(
            name: "WorkoutCore",
            dependencies: ["CoreModel"],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(
            name: "WorkoutCoreTests",
            dependencies: ["WorkoutCore", "CoreModel"],
            resources: [.copy("Recordings")],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
    ]
)
