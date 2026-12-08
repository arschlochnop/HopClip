// ClipType.swift
// 定义剪贴板条目类型与富文本子格式

import Foundation
import GRDB

/// 剪贴板条目的内容类型
public enum ClipType: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    /// 纯文本
    case text = "text"
    /// 富文本（RTF / HTML，同时保存纯文本用于检索与纯文本粘贴）
    case richText = "rich_text"
    /// 图片（统一归一化为 PNG）
    case image = "image"
    /// 文件路径引用列表
    case file = "file"
}

/// 富文本原始数据的格式标识
public enum RichTextFormat: String, Codable, Sendable, DatabaseValueConvertible {
    case rtf = "rtf"
    case html = "html"

    /// 对应的 blob 文件扩展名
    public var fileExtension: String {
        switch self {
        case .rtf: return "rtf"
        case .html: return "html"
        }
    }
}

/// 图片离线 OCR 处理状态（v3 起用于避免重复扫描图片）
public enum OCRStatus: Int, Codable, Sendable, DatabaseValueConvertible {
    /// 尚未识别（默认态）
    case pending = 0
    /// 已识别出有效文字并写入 ocr_text 与全文索引
    case completed = 1
    /// 已处理但无有效文字或识别失败（不再重复入队）
    case emptyOrFailed = 2
}
