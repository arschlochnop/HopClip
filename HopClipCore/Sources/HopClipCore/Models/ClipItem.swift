// ClipItem.swift
// clips 主表的完整领域模型与 GRDB Record 映射

import Foundation
import GRDB

/// 剪贴板历史条目的完整记录（用于详情预览与粘贴，列表页请使用轻量模型 ClipListItem）
public struct ClipItem: Codable, Equatable, Sendable, Identifiable {
    public var id: Int64
    public var type: ClipType
    /// 入库的纯文本（1MB 以内为全文；超 1MB 为前 1MB 截断文本，完整原文见 blobPath）
    public var textContent: String?
    /// 折叠换行后的首行摘要（<=200 字符），供列表页轻量渲染
    public var previewText: String
    /// 去重唯一哈希（SHA-256 十六进制）
    public var contentHash: String
    /// 首次复制时的来源应用 Bundle ID
    public var sourceBundleID: String?
    /// 首次复制时的来源应用名称
    public var sourceAppName: String?
    /// 首次创建时间戳（Unix 秒）
    public var createdAt: TimeInterval
    /// 最近一次复制或从历史粘贴的时间戳（Unix 秒）
    public var lastUsedAt: TimeInterval
    /// 使用次数（首次复制为 1，再次复制或粘贴时 +1）
    public var useCount: Int
    /// 是否置顶
    public var isPinned: Bool
    /// 原始内容字节大小（大文本为完整原文 UTF-8 字节数；富文本为原始 RTF/HTML 字节数；图片为 PNG 字节数）
    public var byteSize: Int
    /// 文本字符数（纯文本/富文本为完整原文字符数）
    public var charCount: Int?
    /// 相对 blobs/ 目录的路径（图片原图、超 1MB 大文本、富文本原始 RTF/HTML）
    public var blobPath: String?
    /// 富文本原始格式（仅 richText 使用）
    public var richFormat: RichTextFormat?
    /// 相对 thumbnails/ 目录的路径（仅 image 使用，最长边 400px）
    public var thumbnailPath: String?
    /// 图片像素宽度（仅 image 使用）
    public var imageWidth: Int?
    /// 图片像素高度（仅 image 使用）
    public var imageHeight: Int?
    /// 自定义别名 / 备注（v3 新增，可参与全文检索）
    public var title: String?
    /// 图片离线 OCR 提取的文字（v3 新增，与 textContent 隔离，不影响原图粘贴）
    public var ocrText: String?
    /// 图片 OCR 处理状态（v3 新增）
    public var ocrStatus: OCRStatus
    /// 置顶条目可选单键热键（v3 新增，单字符，局部唯一）
    public var pinShortcut: String?

    public init(
        id: Int64,
        type: ClipType,
        textContent: String?,
        previewText: String,
        contentHash: String,
        sourceBundleID: String?,
        sourceAppName: String?,
        createdAt: TimeInterval,
        lastUsedAt: TimeInterval,
        useCount: Int,
        isPinned: Bool,
        byteSize: Int,
        charCount: Int?,
        blobPath: String?,
        richFormat: RichTextFormat?,
        thumbnailPath: String?,
        imageWidth: Int?,
        imageHeight: Int?,
        title: String? = nil,
        ocrText: String? = nil,
        ocrStatus: OCRStatus = .pending,
        pinShortcut: String? = nil
    ) {
        self.id = id
        self.type = type
        self.textContent = textContent
        self.previewText = previewText
        self.contentHash = contentHash
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
        self.isPinned = isPinned
        self.byteSize = byteSize
        self.charCount = charCount
        self.blobPath = blobPath
        self.richFormat = richFormat
        self.thumbnailPath = thumbnailPath
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.title = title
        self.ocrText = ocrText
        self.ocrStatus = ocrStatus
        self.pinShortcut = pinShortcut
    }

    /// 文本是否因为超过 1MB 而在数据库中被截断（完整原文位于 blob）
    public var isTextTruncatedInDatabase: Bool {
        guard type == .text || type == .richText else { return false }
        guard let storedText = textContent else { return false }
        if let charCount, charCount > storedText.count {
            return true
        }
        return type == .text && blobPath != nil
    }
}

extension ClipItem: FetchableRecord, TableRecord {
    public static let databaseTableName = "clips"

    public enum Columns {
        public static let id = Column("id")
        public static let type = Column("type")
        public static let textContent = Column("text_content")
        public static let previewText = Column("preview_text")
        public static let contentHash = Column("content_hash")
        public static let sourceBundleID = Column("source_bundle_id")
        public static let sourceAppName = Column("source_app_name")
        public static let createdAt = Column("created_at")
        public static let lastUsedAt = Column("last_used_at")
        public static let useCount = Column("use_count")
        public static let isPinned = Column("is_pinned")
        public static let byteSize = Column("byte_size")
        public static let charCount = Column("char_count")
        public static let blobPath = Column("blob_path")
        public static let richFormat = Column("rich_format")
        public static let thumbnailPath = Column("thumbnail_path")
        public static let imageWidth = Column("image_width")
        public static let imageHeight = Column("image_height")
        public static let title = Column("title")
        public static let ocrText = Column("ocr_text")
        public static let ocrStatus = Column("ocr_status")
        public static let pinShortcut = Column("pin_shortcut")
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
        case title
        case ocrText = "ocr_text"
        case ocrStatus = "ocr_status"
        case pinShortcut = "pin_shortcut"
    }
}
