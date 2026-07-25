import Foundation

final class UserDefaultsReminderKeyValuePersistence: ReminderKeyValuePersisting {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    func stringArray(forKey key: String) -> [String]? {
        defaults.stringArray(forKey: key)
    }

    func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func containsValue(forKey key: String) -> Bool {
        defaults.object(forKey: key) != nil
    }

    @discardableResult
    func persist(_ data: Data, forKey key: String) -> Bool {
        defaults.set(data, forKey: key)
        return defaults.data(forKey: key) == data
    }

    @discardableResult
    func persist(_ strings: [String], forKey key: String) -> Bool {
        defaults.set(strings, forKey: key)
        return defaults.stringArray(forKey: key) == strings
    }

    func removeValue(forKey key: String) {
        defaults.removeObject(forKey: key)
    }
}

enum ReminderChainStoreFactory {
    static func make(defaults: UserDefaults = .standard) -> ReminderChainStore {
        ReminderChainStore(
            persistence: UserDefaultsReminderKeyValuePersistence(defaults: defaults)
        )
    }
}
