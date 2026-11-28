import BodyStressTimeline
import Foundation

nonisolated enum WidgetCache {
    static let kind = "BodyStressRecent"

    static var configured: Bool { groupName != nil }

    private static var groupName: String? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "BodyStressAppGroup") as? String,
              group.hasPrefix("group.") else { return nil }
        return group
    }

    private static var file: URL? {
        guard let groupName else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupName)?
            // V1 snapshots had no pause deadline. Never read them after the upgrade.
            .appendingPathComponent("recent-bands-v2.json", isDirectory: false)
    }

    private static let consentKey = "shareRecentBands.v1"
    private static var sharedDefaults: UserDefaults? {
        guard file != nil, let groupName else { return nil }
        return UserDefaults(suiteName: groupName)
    }

    static var enabled: Bool { sharedDefaults?.bool(forKey: consentKey) == true }

    static func setEnabled(_ value: Bool) throws {
        guard let sharedDefaults else { throw CacheError.noContainer }
        // The extension checks this gate independently of whether stale file deletion succeeds.
        sharedDefaults.set(value, forKey: consentKey)
    }

    static func load() -> WidgetSnapshot? {
        guard enabled, let file, let data = try? Data(contentsOf: file), data.count < 8_192 else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    static func store(_ snapshot: WidgetSnapshot?) throws {
        guard let file else { throw CacheError.noContainer }
        if let snapshot {
            guard enabled else { throw CacheError.noConsent }
            try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else {
            do { try FileManager.default.removeItem(at: file) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
        }
    }

    private enum CacheError: Error { case noContainer, noConsent }
}
