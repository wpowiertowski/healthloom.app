// PCCContextSizeCache.swift
//
// WP-138: the Apple cloud model's context window, read once. Budgets are
// read synchronously (`ModelCatalog.tokenBudget(for:)`), but
// `PrivateCloudComputeLanguageModel.contextSize` is async and asks Apple.
// The first ask starts the read and answers nil, so Apple's quoted figure
// stands in for that turn; every later ask answers the real window. A read
// that fails is asked again on the next turn.

import Foundation

@MainActor
final class PCCContextSizeCache {
    private let read: @Sendable () async -> Int?
    private(set) var value: Int?
    private var reading: Task<Void, Never>?

    /// `read` is the I/O seam: production asks the PCC model, tests count
    /// and script the answers.
    init(read: @escaping @Sendable () async -> Int?) {
        self.read = read
    }

    /// The window if known; otherwise starts one read (never two at once)
    /// and answers nil.
    func current() -> Int? {
        if value == nil, reading == nil {
            reading = Task { [read] in
                let size = await read()
                self.value = size
                self.reading = nil
            }
        }
        return value
    }

    /// The read in flight, for tests to wait on.
    func settle() async {
        await reading?.value
    }
}
