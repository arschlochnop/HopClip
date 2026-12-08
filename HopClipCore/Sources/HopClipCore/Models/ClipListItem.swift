// ClipListItem.swift
// 左侧历史列表使用的轻量投影模型（不读取 text_content，严格控制常驻内存）

import Foundation
import GRDB

/// 列表页轻量条目模型，仅包含单行渲染与 Keyset 分页所需字段
public struct ClipListItem: Codable, Equatable, Sendable, Identifiable, FetchableRecord {
    public var id: Int64
    public var type: ClipType
    public var title: String?
    public var previewText: String
    /// 图片离线 OCR 前 160 字符摘要（仅已完成 OCR 的图片非空，严格控制列表内存）
    public var ocrPreview: String?
    public var ocrStatus: OCRStatus
    public var pinShortcut: String?
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var lastUsedAt: TimeInterval
    public var isPinned: Bool
    public var thumbnailPath: String?
    public var imageWidth: Int?
    public var imageHeight: Int?

    public init(
        id: Int64,
        type: ClipType,
        previewText: String,
        sourceBundleID: String?,
        sourceAppName: String?,
        lastUsedAt: TimeInterval,
        isPinned: Bool,
        thumbnailPath: String?,
        imageWidth: Int?,
        imageHeight: Int?,
        title: String? = nil,
        ocrPreview: String? = nil,
        ocrStatus: OCRStatus = .pending,
        pinShortcut: String? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.previewText = previewText
        self.ocrPreview = ocrPreview
        self.ocrStatus = ocrStatus
        self.pinShortcut = pinShortcut
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.lastUsedAt = lastUsedAt
        self.isPinned = isPinned
        self.thumbnailPath = thumbnailPath
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    /// 供 Keyset 分页使用的游标
    public var keysetCursor: KeysetCursor {
        KeysetCursor(isPinned: isPinned, lastUsedAt: lastUsedAt, id: id)
    }

    /// 是否已有可展示的 OCR 识别文字
    public var hasOCRText: Bool {
        type == .image && ocrStatus == .completed && !(ocrPreview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case title
        case previewText = "preview_text"
        case ocrPreview = "ocr_preview"
        case ocrStatus = "ocr_status"
        case pinShortcut = "pin_shortcut"
        case sourceBundleID = "source_bundle_id"
        case sourceAppName = "source_app_name"
        case lastUsedAt = "last_used_at"
        case isPinned = "is_pinned"
        case thumbnailPath = "thumbnail_path"
        case imageWidth = "image_width"
        case imageHeight = "image_height"
    }

    /// 列表查询的标准列清单（不包含大块 text_content / 完整 ocr_text）
    public static let selectColumnSQL = """
        id, type, title, preview_text, SUBSTR(ocr_text, 1, 160) AS ocr_preview, \
        ocr_status, pin_shortcut, source_bundle_id, source_app_name, \
        last_used_at, is_pinned, thumbnail_path, image_width, image_height
        """

    /// 带表别名的标准列清单（用于 JOIN clips c 查询）
    public static func aliasedSelectColumnSQL(_ alias: String) -> String {
        """
        \(alias).id, \(alias).type, \(alias).title, \(alias).preview_text, \
        SUBSTR(\(alias).ocr_text, 1, 160) AS ocr_preview, \
        \(alias).ocr_status, \(alias).pin_shortcut, \
        \(alias).source_bundle_id, \(alias).source_app_name, \
        \(alias).last_used_at, \(alias).is_pinned, \(alias).thumbnail_path, \
        \(alias).image_width, \(alias).image_height
        """
    }
}
