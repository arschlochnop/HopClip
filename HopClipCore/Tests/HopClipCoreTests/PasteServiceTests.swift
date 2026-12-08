// PasteServiceTests.swift
// 阶段 5 PasteService 单元测试：写回->关闭面板->模拟 ⌘V 严格时序、纯文本粘贴、无辅助功能权限降级、仅复制

import AppKit
import Foundation
import XCTest
@testable import HopClipCore

@MainActor
final class PasteServiceTests: XCTestCase {
    private var tempDir: URL!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!
    private var mockPasteboard: MockOrderedPasteboardWriter!
    private var mockAccessibility: MockAccessibilityChecker!
    private var mockSynthesizer: MockKeySynthesizer!
    private var pasteService: PasteService!
    private var eventLog: EventSequenceLog!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipPasteServiceTests-\(UUID().uuidString)", isDirectory: true)
        let paths = StoragePaths(rootDirectoryURL: tempDir)
        try paths.ensureDirectoriesExist()
        dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
        blobStore = try BlobStore(
            blobsDirectoryURL: paths.blobsDirectoryURL,
            thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
        )
        storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)

        eventLog = EventSequenceLog()
        mockPasteboard = MockOrderedPasteboardWriter(log: eventLog)
        mockAccessibility = MockAccessibilityChecker(isTrusted: true)
        mockSynthesizer = MockKeySynthesizer(log: eventLog)

        let writer = ClipboardWriter(storage: storage, pasteboard: mockPasteboard, monitor: nil)
        pasteService = PasteService(
            clipboardWriter: writer,
            accessibilityChecker: mockAccessibility,
            keySynthesizer: mockSynthesizer,
            settleDelayNanoseconds: 0
        )
    }

    override func tearDownWithError() throws {
        pasteService = nil
        storage = nil
        blobStore = nil
        dbManager = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    /// 验证已授权时的严格时序：写回剪贴板 -> 关闭面板 -> 等待修饰键释放 -> 发送 ⌘V
    func testPasteEnforcesExactOrderWhenAuthorized() async throws {
        let saved = try await storage.save(ClipDraft(payload: .text("自动粘贴内容"), timestamp: 1_000))
        let log = eventLog!

        let outcome = try await pasteService.paste(
            item: saved.item,
            asPlainText: false,
            beforeSynthesizingKey: {
                log.record("close_panel")
            }
        )

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(mockPasteboard.writtenStrings[.string], "自动粘贴内容")
        XCTAssertEqual(
            log.events,
            ["write_pasteboard", "close_panel", "wait_modifiers", "send_cmd_v"]
        )

        let updated = try await storage.fetchItem(id: saved.item.id)
        XCTAssertEqual(updated?.useCount, 2)
    }

    /// 验证 ⇧Enter 纯文本粘贴剥离富文本格式后模拟 ⌘V
    func testPlainTextPasteStripsRichFormatAndSendsCommandV() async throws {
        let rtfData = Data("{\\rtf1\\ansi Styled Text}".utf8)
        let saved = try await storage.save(
            ClipDraft(
                payload: .richText(plainText: "Styled Text", rawData: rtfData, format: .rtf),
                timestamp: 1_000
            )
        )

        let outcome = try await pasteService.paste(
            item: saved.item,
            asPlainText: true,
            beforeSynthesizingKey: {}
        )

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(mockPasteboard.writtenStrings[.string], "Styled Text")
        XCTAssertNil(mockPasteboard.writtenData[.rtf])
        XCTAssertEqual(mockSynthesizer.commandVCount, 1)
    }

    /// 验证未授予辅助功能权限时降级为“仅复制到剪贴板”，绝不发送 CGEvent
    func testFallsBackToCopyOnlyWhenAccessibilityNotTrusted() async throws {
        mockAccessibility.isTrusted = false
        let saved = try await storage.save(ClipDraft(payload: .text("无权限降级内容"), timestamp: 1_000))
        let log = eventLog!

        let outcome = try await pasteService.paste(
            item: saved.item,
            asPlainText: false,
            beforeSynthesizingKey: {
                log.record("close_panel")
            }
        )

        XCTAssertEqual(outcome, .copiedWithoutAccessibilityPermission)
        XCTAssertEqual(mockPasteboard.writtenStrings[.string], "无权限降级内容")
        XCTAssertEqual(mockSynthesizer.commandVCount, 0)
        XCTAssertEqual(log.events, ["write_pasteboard", "close_panel"])
    }

    /// 验证 ⌘C 仅复制不触发模拟粘贴也不增加 useCount
    func testCopyOnlyWritesWithoutSynthesizingOrIncrementingUseCount() async throws {
        let saved = try await storage.save(ClipDraft(payload: .text("仅复制内容"), timestamp: 1_000))

        let outcome = try await pasteService.copyOnly(item: saved.item)
        XCTAssertEqual(outcome, .copiedOnly)
        XCTAssertEqual(mockPasteboard.writtenStrings[.string], "仅复制内容")
        XCTAssertEqual(mockSynthesizer.commandVCount, 0)

        let fetched = try await storage.fetchItem(id: saved.item.id)
        XCTAssertEqual(fetched?.useCount, 1)
    }
}

// MARK: - 线程安全测试桩

private final class EventSequenceLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func record(_ event: String) {
        lock.withLock { storage.append(event) }
    }

    var events: [String] {
        lock.withLock { storage }
    }
}

@MainActor
private final class MockOrderedPasteboardWriter: PasteboardWriting {
    private let log: EventSequenceLog
    var writtenStrings: [NSPasteboard.PasteboardType: String] = [:]
    var writtenData: [NSPasteboard.PasteboardType: Data] = [:]

    init(log: EventSequenceLog) {
        self.log = log
    }

    func clearContents() {
        writtenStrings = [:]
        writtenData = [:]
        log.record("write_pasteboard")
    }

    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) {
        writtenStrings[dataType] = string
    }

    func setData(_ data: Data, forType dataType: NSPasteboard.PasteboardType) {
        writtenData[dataType] = data
    }

    func writeFileURLs(_ urls: [URL]) {}
}

private final class MockAccessibilityChecker: AccessibilityChecking, @unchecked Sendable {
    var isTrusted: Bool

    init(isTrusted: Bool) {
        self.isTrusted = isTrusted
    }

    func requestAccessPrompt() -> Bool { isTrusted }
    func openSystemSettings() {}
}

private final class MockKeySynthesizer: KeyEventSynthesizing, @unchecked Sendable {
    private let log: EventSequenceLog
    private let lock = NSLock()
    private var _commandVCount = 0

    var commandVCount: Int {
        lock.withLock { _commandVCount }
    }

    init(log: EventSequenceLog) {
        self.log = log
    }

    func waitForConflictingModifiersRelease() async {
        log.record("wait_modifiers")
    }

    func sendCommandV() throws {
        lock.withLock { _commandVCount += 1 }
        log.record("send_cmd_v")
    }
}
