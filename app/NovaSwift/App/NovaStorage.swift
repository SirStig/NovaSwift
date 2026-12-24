import Foundation

/// tvOS only allows writing in Caches, which the system may purge.
enum NovaStorage {
    static var root: URL {
        #if os(tvOS)
        (try? FileManager.default.url(for: .cachesDirectory,
                                      in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        #else
        (try? FileManager.default.url(for: .applicationSupportDirectory,
                                      in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        #endif
    }
}
