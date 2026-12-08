// ClipDraft.swift
// 写入 Storage 层时的输入草稿模型（承载各种剪贴板内容类型）

import Foundation

/// 待保存的剪贴板内容载荷
public enum ClipPayload: Sendable, Equatable {
    /// 纯文本
    case text(String)
    /// 富文本（同时携带纯文本与原始 RTF/HTML 字节）
    case richText(plainText: String, rawData: Data, format: RichTextFormat)
    /// 图片（已归一化为 PNG 字节，附带像素尺寸）
    case image(pngData: Data, width: Int, height: Int)
    /// 文件引用路径列表（不拷贝原文件）
    case files([String])
}

/// 写入存储层的剪贴板草稿
public struct ClipDraft: Sendable, Equatable {
    public var payload: ClipPayload
    public var sourceBundleID: String?
    public var sourceAppName: String?
    /// 复制发生的时间戳（Unix 秒），默认为当前时间
    public var timestamp: TimeInterval

    public init(
        payload: ClipPayload,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.payload = payload
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.timestamp = timestamp
    }
}

/// 保存操作的结果，明确区分新建、去重命中以及纯文本升级为富文本
public struct SaveClipResult: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// 全新记录已插入
        case inserted
        /// 命中已有 hash，仅更新 last_used_at 与 use_count
        case deduplicated
        /// 命中已有纯文本 hash，并将其升级为富文本（补存原始 RTF/HTML）
        case upgradedToRichText
    }

    public let item: ClipItem
    public let action: Action

    public init(item: ClipItem, action: Action) {
        self.item = item
        self.action = action
    }
}
