// NetworkCache.swift
//
// WP-179: nothing HealthLoom fetches is kept by the network layer. Its own
// requests use a session without a cache (`URLSession.uncached`); this turns
// the app-wide one off for anything else, and deletes what builds before
// WP-179 left in it: Google's replies with health data, and the sign-in
// token each request carried.

import Foundation

enum NetworkCache {
    /// First thing at launch, before a request opens the cache.
    static func turnOff(directory: URL? = appCacheDirectory) {
        if let directory {
            for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"] {
                try? FileManager.default.removeItem(at: directory.appending(path: name))
            }
        }
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
    }

    /// Where iOS puts an app's shared cache: Library/Caches/<bundle id>.
    private static var appCacheDirectory: URL? {
        guard let bundle = Bundle.main.bundleIdentifier else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: bundle, directoryHint: .isDirectory)
    }
}
