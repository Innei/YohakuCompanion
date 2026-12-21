import Foundation

/// Thread-safe ownership of the durable History suppression set.
///
/// Publication must be synchronous at the caller's generation gate: an actor
/// hop between checking the generation and removing suppression would reopen a
/// privacy-stale visibility race. The lock therefore protects only this small
/// set and its durable copy; all SwiftData access remains actor isolated.
final class SuppressedReportRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL?
    private let defaults: UserDefaults
    private let defaultsKey: String
    private var reportIDs: Set<UUID>
    private var defaultsHoldIDs: Bool

    // Every report changes this set twice. UserDefaults would rewrite the whole
    // preferences file through cfprefsd each time, so it is only the fallback
    // for a failed file write and the source for stores created before the file.
    init(fileURL: URL?, defaults: UserDefaults, defaultsKey: String) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        let legacyIDs = defaults.stringArray(forKey: defaultsKey)
        let fileIDs = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        reportIDs = Set((fileIDs + (legacyIDs ?? [])).compactMap(UUID.init(uuidString:)))
        defaultsHoldIDs = legacyIDs != nil
        if defaultsHoldIDs { persistLocked() }
    }

    func snapshot() -> Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        return reportIDs
    }

    @discardableResult
    func insert(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let wasInserted = reportIDs.insert(id).inserted
        if wasInserted {
            persistLocked()
        }
        return wasInserted
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard reportIDs.remove(id) != nil else { return false }
        persistLocked()
        return true
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        guard !reportIDs.isEmpty else { return }
        reportIDs.removeAll()
        persistLocked()
    }

    private func persistLocked() {
        let identifiers = reportIDs.map(\.uuidString).sorted()
        if writeFile(identifiers) {
            if defaultsHoldIDs {
                defaults.removeObject(forKey: defaultsKey)
                defaultsHoldIDs = false
            }
        } else {
            defaults.set(identifiers, forKey: defaultsKey)
            defaultsHoldIDs = true
        }
    }

    private func writeFile(_ identifiers: [String]) -> Bool {
        guard let fileURL else { return false }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(identifiers).write(to: fileURL, options: .atomic)
            return true
        } catch {
            NSLog("Suppressed report registry write failed: \(error.localizedDescription)")
            return false
        }
    }
}
