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
