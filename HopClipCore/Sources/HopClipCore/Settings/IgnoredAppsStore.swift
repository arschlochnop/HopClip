// IgnoredAppsStore.swift
// 可配置的忽略应用列表（默认包含 1Password、Bitwarden、钥匙串访问）

import Foundation

/// 管理用户配置的忽略应用 Bundle ID 列表（线程安全，支持持久化到 UserDefaults）
public final class IgnoredAppsStore: IgnoredAppsProviding, @unchecked Sendable {
    /// 默认忽略的密码管理与敏感应用 Bundle ID
    public static let defaultIgnoredBundleIDs: [String] = [
        "com.1password.1password",       // 1Password 8
        "com.agilebits.onepassword7",    // 1Password 7
        "com.bitwarden.desktop",         // Bitwarden
        "com.apple.keychainaccess"       // 钥匙串访问（Keychain Access）
    ]

    public static let userDefaultsKey = "com.hopclip.ignoredAppBundleIDs"

    private let userDefaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    private var cachedNormalizedSet: Set<String>
    private var orderedBundleIDs: [String]

    public init(
        userDefaults: UserDefaults = .standard,
        key: String = IgnoredAppsStore.userDefaultsKey
    ) {
        self.userDefaults = userDefaults
        self.key = key

        if let saved = userDefaults.stringArray(forKey: key) {
            let cleaned = Self.deduplicatePreservingOrder(saved)
            self.orderedBundleIDs = cleaned
            self.cachedNormalizedSet = Set(cleaned.map { $0.lowercased() })
        } else {
            self.orderedBundleIDs = Self.defaultIgnoredBundleIDs
            self.cachedNormalizedSet = Set(Self.defaultIgnoredBundleIDs.map { $0.lowercased() })
        }
    }

    /// 当前配置的忽略应用 Bundle ID 列表
    public var bundleIDs: [String] {
        lock.withLock { orderedBundleIDs }
    }

    /// 判断给定 Bundle ID 是否位于忽略列表中（大小写不敏感）
    public func isIgnored(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return lock.withLock {
            cachedNormalizedSet.contains(normalized)
        }
    }

    /// 添加一个忽略应用 Bundle ID
    public func add(bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock {
            let lower = trimmed.lowercased()
            guard !cachedNormalizedSet.contains(lower) else { return }
            orderedBundleIDs.append(trimmed)
            cachedNormalizedSet.insert(lower)
            userDefaults.set(orderedBundleIDs, forKey: key)
        }
    }

    /// 移除指定 Bundle ID（大小写不敏感）
    public func remove(bundleID: String) {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        lock.withLock {
            orderedBundleIDs.removeAll { $0.lowercased() == lower }
            cachedNormalizedSet.remove(lower)
            userDefaults.set(orderedBundleIDs, forKey: key)
        }
    }

    /// 整体替换忽略列表
    public func setBundleIDs(_ newList: [String]) {
        let cleaned = Self.deduplicatePreservingOrder(newList)
        lock.withLock {
            orderedBundleIDs = cleaned
            cachedNormalizedSet = Set(cleaned.map { $0.lowercased() })
            userDefaults.set(orderedBundleIDs, forKey: key)
        }
    }

    /// 恢复默认忽略列表
    public func resetToDefaults() {
        setBundleIDs(Self.defaultIgnoredBundleIDs)
    }

    private static func deduplicatePreservingOrder(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in list {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if seen.insert(lower).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}
