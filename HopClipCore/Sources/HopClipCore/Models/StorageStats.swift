// StorageStats.swift
// 存储统计模型、可选清理策略配置（默认关闭）与 JSON 导出记录模型

import Foundation

/// 存储空间与条目统计（SPEC 3.6）
public struct StorageStats: Equatable, Sendable {
    /// 历史总条目数
    public let totalCount: Int
    /// 置顶条目数
    public let pinnedCount: Int
    /// SQLite 主库及 WAL/SHM 文件总字节数
    public let databaseBytes: UInt64
    /// blobs/ 目录总字节数
    public let blobsBytes: UInt64
    /// thumbnails/ 目录总字节数
    public let thumbnailsBytes: UInt64

    /// 数据库 + 大对象 + 缩略图总占用字节数
    public var totalDiskBytes: UInt64 {
        databaseBytes + blobsBytes + thumbnailsBytes
    }

    public init(
        totalCount: Int,
        pinnedCount: Int,
        databaseBytes: UInt64,
        blobsBytes: UInt64,
        thumbnailsBytes: UInt64
    ) {
        self.totalCount = totalCount
        self.pinnedCount = pinnedCount
        self.databaseBytes = databaseBytes
        self.blobsBytes = blobsBytes
        self.thumbnailsBytes = thumbnailsBytes
    }
}

/// 可选的历史清理策略（默认全部关闭，永不删除任何记录；启用时所有维度均跳过置顶项）
public struct RetentionPolicy: Codable, Equatable, Sendable {
    /// 按保留天数清理（nil 表示关闭；例如 90 表示清理 last_used_at 超过 90 天的非置顶条目）
    public var maxAgeDays: Int?
    /// 按最大条数清理（nil 表示关闭；例如 100_000 表示仅保留最近 10 万条非置顶条目）
    public var maxItemCount: Int?

    public static let disabled = RetentionPolicy(maxAgeDays: nil, maxItemCount: nil)

    public init(maxAgeDays: Int? = nil, maxItemCount: Int? = nil) {
        self.maxAgeDays = maxAgeDays.map { max(1, $0) }
        self.maxItemCount = maxItemCount.map { max(1, $0) }
    }

    public var isEnabled: Bool {
        maxAgeDays != nil || maxItemCount != nil
    }
}

/// 持久化管理 RetentionPolicy（基于 UserDefaults）
public final class RetentionPolicyStore: @unchecked Sendable {
    public static let userDefaultsKey = "com.hopclip.retentionPolicy"

    private let userDefaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    private var cachedPolicy: RetentionPolicy

    public init(
        userDefaults: UserDefaults = .standard,
        key: String = RetentionPolicyStore.userDefaultsKey
    ) {
        self.userDefaults = userDefaults
        self.key = key
        if let data = userDefaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(RetentionPolicy.self, from: data) {
            self.cachedPolicy = decoded
        } else {
            self.cachedPolicy = .disabled
        }
    }

    public var policy: RetentionPolicy {
        lock.withLock { cachedPolicy }
    }

    public func update(_ newPolicy: RetentionPolicy) {
        lock.withLock {
            cachedPolicy = newPolicy
            if let data = try? JSONEncoder().encode(newPolicy) {
                userDefaults.set(data, forKey: key)
            }
        }
    }
}

/// JSON 导出单条记录结构（仅含文本与元数据，blob 以相对路径引用，不打包二进制文件）
public struct ClipExportRecord: Codable, Equatable, Sendable {
    public let id: Int64
    public let type: String
    public let textContent: String?
    public let previewText: String
    public let contentHash: String
    public let sourceBundleID: String?
    public let sourceAppName: String?
    public let createdAt: TimeInterval
    public let lastUsedAt: TimeInterval
    public let useCount: Int
    public let isPinned: Bool
    public let byteSize: Int
    public let charCount: Int?
    public let blobPath: String?
    public let richFormat: String?
    public let thumbnailPath: String?
    public let imageWidth: Int?
    public let imageHeight: Int?

    public init(from item: ClipItem) {
        self.id = item.id
        self.type = item.type.rawValue
        self.textContent = item.textContent
        self.previewText = item.previewText
        self.contentHash = item.contentHash
        self.sourceBundleID = item.sourceBundleID
        self.sourceAppName = item.sourceAppName
        self.createdAt = item.createdAt
        self.lastUsedAt = item.lastUsedAt
        self.useCount = item.useCount
        self.isPinned = item.isPinned
        self.byteSize = item.byteSize
        self.charCount = item.charCount
        self.blobPath = item.blobPath
        self.richFormat = item.richFormat?.rawValue
        self.thumbnailPath = item.thumbnailPath
        self.imageWidth = item.imageWidth
        self.imageHeight = item.imageHeight
    }

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case textContent = "text_content"
        case previewText = "preview_text"
        case contentHash = "content_hash"
        case sourceBundleID = "source_bundle_id"
        case sourceAppName = "source_app_name"
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
        case useCount = "use_count"
        case isPinned = "is_pinned"
        case byteSize = "byte_size"
        case charCount = "char_count"
        case blobPath = "blob_path"
        case richFormat = "rich_format"
        case thumbnailPath = "thumbnail_path"
        case imageWidth = "image_width"
        case imageHeight = "image_height"
    }
}
