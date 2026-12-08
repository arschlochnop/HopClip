// CJKTokenizer.swift
// 应用层 CJK 二元切分工具：为 2 字中文词提供独立 FTS5 倒排索引支持，消除百万条记录下最坏情况全表 LIKE 扫描

import Foundation

/// CJK 汉字识别与二元切分（Bigram）工具
public enum CJKTokenizer {
    /// 判断 Unicode 标量是否属于中日韩统一表意文字（含扩展区与兼容区）
    @inline(__always)
    public static func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)      // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v)      // CJK Extension A
            || (0xF900...0xFAFF).contains(v)      // CJK Compatibility Ideographs
            || (0x20000...0x2A6DF).contains(v)    // CJK Extension B
            || (0x2A700...0x2CEAF).contains(v)    // CJK Extensions C/D/E
            || (0x2CEB0...0x323AF).contains(v)    // CJK Extensions F/G/H
    }

    /// 判断搜索关键词是否为纯 2 字符 CJK 词（可直接走 clips_cjk_fts 倒排索引）
    public static func isTwoCharCJK(_ keyword: String) -> Bool {
        var iterator = keyword.unicodeScalars.makeIterator()
        guard let first = iterator.next(),
              let second = iterator.next(),
              iterator.next() == nil else {
            return false
        }
        return isCJKScalar(first) && isCJKScalar(second)
    }

    /// 提取文本中所有相邻 CJK 汉字的去重二元组，并以空格拼接供 FTS5 unicode61 分词器索引
    /// 例："分布式系统架构" -> "分布 布式 式系 系统 统架 架构"
    public static func bigramDocument(from text: String) -> String {
        var seen = Set<UInt64>()
        var output = String()
        var previous: Unicode.Scalar?

        for scalar in text.unicodeScalars {
            if isCJKScalar(scalar) {
                if let prev = previous {
                    // 使用 64 位组合键去重，避免在循环内为重复二元组分配 String
                    let key = (UInt64(prev.value) << 32) | UInt64(scalar.value)
                    if seen.insert(key).inserted {
                        if !output.isEmpty {
                            output.append(" ")
                        }
                        output.unicodeScalars.append(prev)
                        output.unicodeScalars.append(scalar)
                    }
                }
                previous = scalar
            } else {
                previous = nil
            }
        }
        return output
    }
}
