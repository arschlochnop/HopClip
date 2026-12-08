// OCRSettingsStore.swift
// 管理离线 OCR 开关（默认开启，持久化于 UserDefaults）

import Foundation

/// 离线图片 OCR 开关存储
public final class OCRSettingsStore: @unchecked Sendable {
    public static let defaultEnabledKey = "com.hopclip.ocr.enabled"

    private let userDefaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(
        userDefaults: UserDefaults = .standard,
        key: String = OCRSettingsStore.defaultEnabledKey
    ) {
        self.userDefaults = userDefaults
        self.key = key
    }

    /// 是否启用自动离线图片 OCR（默认 true）
    public var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            if userDefaults.object(forKey: key) == nil {
                return true
            }
            return userDefaults.bool(forKey: key)
        }
        set {
            lock.lock()
            userDefaults.set(newValue, forKey: key)
            lock.unlock()
        }
    }
}
