// ClipboardWriter.swift
// 将历史条目写回系统剪贴板（支持超 1MB 原文、富文本原样/纯文本降级、图片与文件引用，并配合 ClipboardMonitor 防止重复入库）

import AppKit
import Foundation

/// 剪贴板写入抽象协议（便于单元测试解耦 NSPasteboard）
@MainActor
public protocol PasteboardWriting: AnyObject {
    func clearContents()
    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType)
    func setData(_ data: Data, forType dataType: NSPasteboard.PasteboardType)
    func writeFileURLs(_ urls: [URL])
}

/// 包装 NSPasteboard.general 的默认写入实现
@MainActor
public final class SystemPasteboardWriter: PasteboardWriting {
    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public func clearContents() {
        pasteboard.clearContents()
    }

    public func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) {
        pasteboard.setString(string, forType: dataType)
    }

    public func setData(_ data: Data, forType dataType: NSPasteboard.PasteboardType) {
        pasteboard.setData(data, forType: dataType)
    }

    public func writeFileURLs(_ urls: [URL]) {
        pasteboard.writeObjects(urls as [NSURL])
    }
}

/// 剪贴板写回服务：负责从 Storage 读取完整内容后写回 NSPasteboard，且触发防自身重复记录
@MainActor
public final class ClipboardWriter {
    private let storage: any ClipStorageProtocol
    private let pasteboard: any PasteboardWriting
    private weak var monitor: (any ClipboardMonitorProtocol)?

    public init(
        storage: any ClipStorageProtocol,
        pasteboard: (any PasteboardWriting)? = nil,
        monitor: (any ClipboardMonitorProtocol)? = nil
    ) {
        self.storage = storage
        self.pasteboard = pasteboard ?? SystemPasteboardWriter()
        self.monitor = monitor
    }

    /// 将指定条目写回系统剪贴板
    /// - Parameters:
    ///   - item: 目标完整条目
    ///   - asPlainText: 是否以纯文本方式写回（对应 ⇧Enter 去除格式）
    ///   - recordUsage: 是否同步更新 last_used_at 与 use_count + 1
    public func write(
        item: ClipItem,
        asPlainText: Bool = false,
        recordUsage: Bool = true
    ) async throws {
        // 先在后台读取可能存在磁盘的完整原文 / blob 数据，避免主线程 I/O
        let fullText: String?
        let rawBlobData: Data?

        switch item.type {
        case .text:
            fullText = try await storage.loadFullText(for: item)
            rawBlobData = nil
        case .richText:
            fullText = try await storage.loadFullText(for: item)
            rawBlobData = asPlainText ? nil : try await storage.loadBlobData(for: item)
        case .image:
            fullText = nil
            rawBlobData = try await storage.loadBlobData(for: item)
        case .file:
            fullText = item.textContent
            rawBlobData = nil
        }

        // 在 performSelfWrite 包裹下写回剪贴板，避免 ClipboardMonitor 将此次写回当作新复制
        let writeAction: () -> Void = { [pasteboard] in
            pasteboard.clearContents()

            switch item.type {
            case .text:
                if let text = fullText {
                    pasteboard.setString(text, forType: .string)
                }

            case .richText:
                if asPlainText {
                    if let text = fullText {
                        pasteboard.setString(text, forType: .string)
                    }
                } else {
                    if let rawBlobData, let format = item.richFormat {
                        switch format {
                        case .rtf:
                            pasteboard.setData(rawBlobData, forType: .rtf)
                        case .html:
                            pasteboard.setData(rawBlobData, forType: .html)
                        }
                    }
                    if let text = fullText {
                        pasteboard.setString(text, forType: .string)
                    }
                }

            case .image:
                if let pngData = rawBlobData {
                    pasteboard.setData(pngData, forType: .png)
                }

            case .file:
                let paths = (fullText ?? "")
                    .split(separator: "\n", omittingEmptySubsequences: true)
                    .map(String.init)
                if asPlainText {
                    pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
                } else {
                    let urls = paths.map { URL(fileURLWithPath: $0) }
                    if !urls.isEmpty {
                        pasteboard.writeFileURLs(urls)
                    }
                }
            }
        }

        if let monitor {
            monitor.performSelfWrite(writeAction)
        } else {
            writeAction()
        }

        if recordUsage {
            _ = try await storage.markUsed(id: item.id, at: Date().timeIntervalSince1970)
        }
    }
}
