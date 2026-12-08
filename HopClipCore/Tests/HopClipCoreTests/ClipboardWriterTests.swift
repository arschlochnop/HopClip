// ClipboardWriterTests.swift
// 测试 ClipboardWriter 写回系统剪贴板（含超 1MB 原文恢复、富文本原样/纯文本降级、图片/文件写回与防自身重复入库）

import AppKit
import Foundation
import XCTest
@testable import HopClipCore

@MainActor
final class ClipboardWriterTests: XCTestCase {
    private var tempDir: URL!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!
    private var mockWriter: MockPasteboardWriter!
    private var mockReader: MockWriteSyncPasteboardReader!
    private var monitor: ClipboardMonitor!
    private var clipboardWriter: ClipboardWriter!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipWriterTests-\(UUID().uuidString)", isDirectory: true)
        let paths = StoragePaths(rootDirectoryURL: tempDir)
        try paths.ensureDirectoriesExist()
        dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
        blobStore = try BlobStore(
            blobsDirectoryURL: paths.blobsDirectoryURL,
            thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
        )
        storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)

        mockReader = MockWriteSyncPasteboardReader()
        mockWriter = MockPasteboardWriter(linkedReader: mockReader)
        monitor = ClipboardMonitor(
            storage: storage,
            pasteboard: mockReader,
            appProvider: StubAppProvider(),
            ignoredApps: IgnoredAppsStore(userDefaults: UserDefaults(suiteName: "com.hopclip.writer.\(UUID().uuidString)")!)
        )
        clipboardWriter = ClipboardWriter(storage: storage, pasteboard: mockWriter, monitor: monitor)
    }

    override func tearDownWithError() throws {
        clipboardWriter = nil
        monitor = nil
        storage = nil
        blobStore = nil
        dbManager = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    /// 验证超 1MB 大文本写回剪贴板时从 blob 恢复完整原文，且不会触发 monitor 重复入库
    func testWritesOver1MBFullTextFromBlobWithoutReRecording() async throws {
        let fullText = "START_" + String(repeating: "剪贴板大文本", count: 70_000) + "_END"
        XCTAssertGreaterThan(fullText.utf8.count, ContentProcessing.maxInlineTextBytes)

        let saved = try await storage.save(ClipDraft(payload: .text(fullText), timestamp: 1_000))
        XCTAssertTrue(saved.item.isTextTruncatedInDatabase)

        try await clipboardWriter.write(item: saved.item, asPlainText: false, recordUsage: true)

        XCTAssertEqual(mockWriter.lastStrings[.string], fullText)
        // monitor 轮询应忽略本次自身写入
        XCTAssertFalse(monitor.pollIfChanged())
        await monitor.waitForPendingSaves()

        let updated = try await storage.fetchItem(id: saved.item.id)
        // 仅因 recordUsage: true 增加 1 次（总计 2），没有被 monitor 再次重复计数
        XCTAssertEqual(updated?.useCount, 2)
    }

    /// 验证富文本支持 Enter 原样写回（RTF + 纯文本）与 ⇧Enter 纯文本写回（仅纯文本）
    func testRichTextWriteOriginalVsPlainText() async throws {
        let rtf = Data("{\\rtf1\\ansi Bold Text}".utf8)
        let saved = try await storage.save(
            ClipDraft(
                payload: .richText(plainText: "Bold Text", rawData: rtf, format: .rtf),
                timestamp: 1_000
            )
        )

        // 原样写回
        try await clipboardWriter.write(item: saved.item, asPlainText: false, recordUsage: false)
        XCTAssertEqual(mockWriter.lastData[.rtf], rtf)
        XCTAssertEqual(mockWriter.lastStrings[.string], "Bold Text")
        let countAfterCopyOnly = try await storage.fetchItem(id: saved.item.id)?.useCount
        XCTAssertEqual(countAfterCopyOnly, 1)

        // ⇧Enter 纯文本写回（不写 RTF）
        try await clipboardWriter.write(item: saved.item, asPlainText: true, recordUsage: true)
        XCTAssertNil(mockWriter.lastData[.rtf])
        XCTAssertEqual(mockWriter.lastStrings[.string], "Bold Text")
        let countAfterPlainPaste = try await storage.fetchItem(id: saved.item.id)?.useCount
        XCTAssertEqual(countAfterPlainPaste, 2)
    }

    /// 验证图片与文件引用写回（文件 ⇧Enter 降级为路径纯文本）
    func testImageAndFileWriteback() async throws {
        let png = try BlobStoreTests.makeSolidPNG(width: 200, height: 100)
        let imgSaved = try await storage.save(
            ClipDraft(payload: .image(pngData: png, width: 200, height: 100), timestamp: 1_000)
        )

        try await clipboardWriter.write(item: imgSaved.item, asPlainText: false, recordUsage: true)
        XCTAssertEqual(mockWriter.lastData[.png], png)

        let files = ["/tmp/a.txt", "/tmp/b.png"]
        let fileSaved = try await storage.save(ClipDraft(payload: .files(files), timestamp: 2_000))

        // 默认写回 file URLs
        try await clipboardWriter.write(item: fileSaved.item, asPlainText: false, recordUsage: true)
        XCTAssertEqual(mockWriter.lastFileURLs.map(\.path), files)

        // ⇧Enter 写回纯文本路径
        try await clipboardWriter.write(item: fileSaved.item, asPlainText: true, recordUsage: true)
        XCTAssertTrue(mockWriter.lastFileURLs.isEmpty)
        XCTAssertEqual(mockWriter.lastStrings[.string], files.joined(separator: "\n"))
    }
}

// MARK: - 测试桩

@MainActor
private final class MockWriteSyncPasteboardReader: PasteboardReading {
    var changeCount: Int = 0
    var types: [NSPasteboard.PasteboardType] = []
    var strings: [NSPasteboard.PasteboardType: String] = [:]

    func string(forType dataType: NSPasteboard.PasteboardType) -> String? { strings[dataType] }
    func data(forType dataType: NSPasteboard.PasteboardType) -> Data? { nil }
    func readFileURLs() -> [URL] { [] }
}

@MainActor
private final class MockPasteboardWriter: PasteboardWriting {
    private let linkedReader: MockWriteSyncPasteboardReader
    var lastStrings: [NSPasteboard.PasteboardType: String] = [:]
    var lastData: [NSPasteboard.PasteboardType: Data] = [:]
    var lastFileURLs: [URL] = []

    init(linkedReader: MockWriteSyncPasteboardReader) {
        self.linkedReader = linkedReader
    }

    func clearContents() {
        linkedReader.changeCount += 1
        lastStrings = [:]
        lastData = [:]
        lastFileURLs = []
        linkedReader.types = []
        linkedReader.strings = [:]
    }

    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) {
        lastStrings[dataType] = string
        linkedReader.strings[dataType] = string
        linkedReader.types.append(dataType)
    }

    func setData(_ data: Data, forType dataType: NSPasteboard.PasteboardType) {
        lastData[dataType] = data
        linkedReader.types.append(dataType)
    }

    func writeFileURLs(_ urls: [URL]) {
        lastFileURLs = urls
        linkedReader.types.append(.fileURL)
    }
}

@MainActor
private final class StubAppProvider: FrontmostApplicationProviding {
    func frontmostApplication() -> FrontmostAppInfo? {
        FrontmostAppInfo(bundleID: "com.apple.TextEdit", appName: "TextEdit")
    }
}
