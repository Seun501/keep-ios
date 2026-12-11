import Foundation
import Security
import FamilyControls
import ManagedSettings
import DeviceActivity

/// 盖布（12-09 寻定「克管手机」）：App 与两个扩展（Monitor 到点盖／揭、Shield 画盖布）共用的这一份。
/// 每晚网关给的时段里，手机上除 Keep 外的 App 全被系统盖住；Keep 里是一扇门，她敲一声，克 door(phone=分钟) 开一段。
/// 三方之间不走 App Group：选出的「不盖的 App」和盖布上的字放共享钥匙串（keychain-access-groups 同一组）。
enum CoverShared {
    static let store = ManagedSettingsStore(named: ManagedSettingsStore.Name("cover"))
    static let night = DeviceActivityName("night")          // 每晚的时段（repeats）
    static let reshield = DeviceActivityName("reshield")    // 克开的那段到点再盖（一次性）

    /// 盖布上要画的：到几点、克挂在盖布上的话
    struct Info: Codable { var until: Date?; var note: String? }

    // MARK: 盖／揭

    static func shield() {
        let sel = selection()
        store.shield.applicationCategories = .all(except: sel?.applicationTokens ?? [])
        // Safari 不在 App 分类里，按分类盖不住（12-11 寻发现）：网页按分类全盖，Safari 一打开网页就是盖布
        store.shield.webDomainCategories = .all(except: sel?.webDomainTokens ?? [])
    }

    static func unshield() {
        store.shield.applicationCategories = nil
        store.shield.webDomainCategories = nil
    }

    // MARK: 共享钥匙串

    private static var group: String? {
        guard let p = Bundle.main.object(forInfoDictionaryKey: "KeepAppIdPrefix") as? String, !p.isEmpty, !p.hasPrefix("$(") else { return nil }
        return p + "cn.seunk.keep.cover"
    }

    private static func read(_ account: String) -> Data? {
        guard let group else { return nil }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "cn.seunk.keep.cover",
                                kSecAttrAccount as String: account,
                                kSecAttrAccessGroup as String: group,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    private static func write(_ account: String, _ data: Data?) {
        guard let group else { return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "cn.seunk.keep.cover",
                                   kSecAttrAccount as String: account,
                                   kSecAttrAccessGroup as String: group]
        SecItemDelete(base as CFDictionary)
        guard let data else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func selection() -> FamilyActivitySelection? {
        read("selection").flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) }
    }

    static func saveSelection(_ s: FamilyActivitySelection) {
        write("selection", try? JSONEncoder().encode(s))
    }

    static func info() -> Info {
        read("info").flatMap { try? JSONDecoder().decode(Info.self, from: $0) } ?? Info()
    }

    static func saveInfo(_ i: Info) {
        write("info", try? JSONEncoder().encode(i))
    }
}
