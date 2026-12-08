// ContentHasher.swift
// SHA-256 哈希计算、超 1MB UTF-8 安全截断与首行摘要生成

import CryptoKit
import Foundation

/// 存储层内容处理工具集
public enum ContentProcessing {
    /// 数据库内联存储与 FTS5 索引的文本上限：1MB（1,048,576 字节）
    public static let maxInlineTextBytes: Int = 1_048_576

    /// 列表首行摘要最大字符数
    public static let maxPreviewCharacters: Int = 200

    /// 计算原始字节的 SHA-256 十六进制字符串（小写 64 位）
    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 计算字符串的 UTF-8 SHA-256 十六进制字符串
    public static func sha256Hex(of string: String) -> String {
        sha256Hex(of: Data(string.utf8))
    }

    /// 根据规格计算 ClipPayload 的去重哈希：
    /// - 文本与富文本：按纯文本 UTF-8 计算，确保同一段文字的纯文本版与富文本版合并去重
    /// - 图片：按归一化后的 PNG 字节计算
    /// - 文件引用：按路径列表（换行拼接）的 UTF-8 计算
    public static func contentHash(for payload: ClipPayload) -> String {
        switch payload {
        case .text(let plainText):
            return sha256Hex(of: plainText)
        case .richText(let plainText, _, _):
            return sha256Hex(of: plainText)
        case .image(let pngData, _, _):
            return sha256Hex(of: pngData)
        case .files(let paths):
            return sha256Hex(of: normalizedFilePathsText(paths))
        }
    }

    /// 将文件路径列表规范化为可存储、可检索的多行文本
    public static func normalizedFilePathsText(_ paths: [String]) -> String {
        paths.joined(separator: "\n")
    }

    /// 按 UTF-8 字节上限安全截断字符串，保证不会在多字节 UTF-8 字符或组合字符中间切断
    public static func truncateUTF8(
        _ text: String,
        maxBytes: Int = maxInlineTextBytes
    ) -> (text: String, wasTruncated: Bool) {
        let utf8 = text.utf8
        guard utf8.count > maxBytes else {
            return (text, false)
        }
        guard maxBytes > 0 else {
            return ("", true)
        }

        // 从字节上限位置向前回退，直到落在合法的 Swift Character（扩展字素簇）边界上
        var candidate = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while candidate > utf8.startIndex {
            if let validIndex = String.Index(candidate, within: text) {
                return (String(text[..<validIndex]), true)
            }
            candidate = utf8.index(before: candidate)
        }
        return ("", true)
    }

    /// 生成列表页单行摘要：仅扫描开头片段（O(1) 避免大文本全量扫描），将换行与制表符折叠为空格
    public static func makePreviewText(
        from text: String,
        maxCharacters: Int = maxPreviewCharacters
    ) -> String {
        // 取前 maxCharacters * 4 个字符做折叠，防止遇到数 MB 文本时遍历全文
        let scanLimit = maxCharacters * 4
        let sample = text.prefix(scanLimit)

        var result = String()
        result.reserveCapacity(min(maxCharacters, sample.count))

        var previousWasWhitespace = true // 自动跳过开头空白
        for scalar in sample.unicodeScalars {
            if result.count >= maxCharacters {
                break
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !previousWasWhitespace {
                    result.append(" ")
                    previousWasWhitespace = true
                }
            } else {
                result.unicodeScalars.append(scalar)
                previousWasWhitespace = false
            }
        }

        // 去掉末尾多余空格
        while result.last == " " {
            result.removeLast()
        }
        return result
    }

    /// 为图片条目生成列表摘要文本（例如 "图片 1920×1080"）
    public static func makeImagePreviewText(width: Int, height: Int) -> String {
        "图片 \(width)×\(height)"
    }

    /// 为文件条目生成列表摘要文本（优先显示首个文件名，多文件附数量）
    public static func makeFilesPreviewText(paths: [String]) -> String {
        guard let firstPath = paths.first else {
            return "文件"
        }
        let firstName = URL(fileURLWithPath: firstPath).lastPathComponent
        if paths.count == 1 {
            return firstName
        }
        return "\(firstName) 等 \(paths.count) 个文件"
    }

    /// 将用户输入词转义为安全的 FTS5 trigram 字面量短语（双引号包裹并转义内部双引号）
    public static func escapeFTS5Term(_ term: String) -> String {
        let escaped = term.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
