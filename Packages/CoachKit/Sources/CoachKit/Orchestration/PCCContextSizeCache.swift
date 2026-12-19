// PCCContextSizeCache.swift
//
// WP-138: the Apple cloud model's context window, read once.
// `PrivateCloudComputeLanguageModel.contextSize` is async and asks Apple;
// the turn budget (`ModelCatalog.tokenBudget(for:)`) awaits it here, so
// every Apple cloud turn -- the first of a launch and a cold-start
// overnight insight included -- is sized from the real window once it can
// be read (review F3). Concurrent asks share one read. A read that fails
// answers nil (Apple's quoted figure stands in) and is asked again next
// turn.

import Foundation

@MainActor
final class PCCContextSizeCache {
    private let read: @Sendable () async -> Int?
    private var value: Int?
    private var reading: Task<Int?, Never>?

    /// `read` is the I/O seam: production asks the PCC model, tests count
    /// and script the answers.
    init(read: @escaping @Sendable () async -> Int?) {
        self.read = read
    }

    /// The window: the known one, the read in flight, or a new read.
    func contextSize() async -> Int? {
        if let value { return value }
        if let reading { return await reading.value }
        let task = Task { [read] in await read() }
        reading = task
        let size = await task.value
        reading = nil
        value = size
        return size
    }
}
