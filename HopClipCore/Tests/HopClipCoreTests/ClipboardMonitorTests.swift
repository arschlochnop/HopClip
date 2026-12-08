// ClipboardMonitorTests.swift
// 阶段 2 单元测试：changeCount 轮询、四种内容解析、TIFF->PNG 与缩略图、来源应用、隐私标记、忽略应用、暂停开关与自身写入防重

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HopClipCore

@MainActor
final class ClipboardMonitorTests: XCTestCase {
    private var tempDir: URL!
    private var dbManager: DatabaseManager!
    private var blobStore: BlobStore!
    private var storage: SQLiteClipStorage!
    private var defaultsSuiteName: String!
    private var testDefaults: UserDefaults!
    private var ignoredAppsStore: IgnoredAppsStore!
    private var mockPasteboard: MockPasteboardReader!
    private var mockAppProvider: MockFrontmostAppProvider!
    private var currentTimestamp: TimeInterval = 10_000

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipMonitorTests-\(UUID().uuidString)", isDirectory: true)
        let paths = StoragePaths(rootDirectoryURL: tempDir)
        try paths.ensureDirectoriesExist()
        dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
        blobStore = try BlobStore(
            blobsDirectoryURL: paths.blobsDirectoryURL,
            thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
        )
        storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)

        defaultsSuiteName = "com.hopclip.tests.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: defaultsSuiteName)!
        ignoredAppsStore = IgnoredAppsStore(userDefaults: testDefaults)
        mockPasteboard = MockPasteboardReader()
        mockAppProvider = MockFrontmostAppProvider(
            currentApp: FrontmostAppInfo(bundleID: "com.apple.Safari", appName: "Safari")
        )
        currentTimestamp = 10_000
    }

    override func tearDownWithError() throws {
        storage = nil
        blobStore = nil
        dbManager = nil
        if let defaultsSuiteName {
            testDefaults?.removePersistentDomain(forName: defaultsSuiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeMonitor() -> ClipboardMonitor {
        ClipboardMonitor(
            storage: storage,
            pasteboard: mockPasteboard,
            appProvider: mockAppProvider,
            ignoredApps: ignoredAppsStore,
            pollInterval: 0.5,
            nowProvider: { [weak self] in
                // 在测试中按顺序递增时间戳
                MainActor.assumeIsolated {
                    guard let self else { return 0 }
                    self.currentTimestamp += 10
                    return self.currentTimestamp
                }
            }
        )
    }

    // MARK: - 1. changeCount 轮询基础与四种类型解析

    func testDoesNotRecordInitialPasteboardOrUnchangedCount() async throws {
        mockPasteboard.setPlainText("启动前已存在的剪贴板内容")
        let monitor = makeMonitor()

        // changeCount 未变时不应入库
        XCTAssertFalse(monitor.pollIfChanged())
        await monitor.waitForPendingSaves()
        let count0 = try await storage.totalCount()
        XCTAssertEqual(count0, 0)

        // 发生新复制后入库
        mockPasteboard.setPlainText("启动后的新复制")
        XCTAssertTrue(monitor.pollIfChanged())
        await monitor.waitForPendingSaves()
        let count1 = try await storage.totalCount()
        XCTAssertEqual(count1, 1)

        // 再次轮询但 changeCount 未变，不再触发
        XCTAssertFalse(monitor.pollIfChanged())
    }

    func testCapturesAllFourContentTypesWithCorrectPriority() async throws {
        let monitor = makeMonitor()

        // 1) 纯文本
        mockAppProvider.currentApp = FrontmostAppInfo(bundleID: "com.apple.Terminal", appName: "Terminal")
        mockPasteboard.setPlainText("git status --short")
        XCTAssertTrue(monitor.pollIfChanged())

        // 2) 富文本（RTF，同时附带 TIFF 预览图，模拟表格/文档应用 -> 应识别为富文本而非图片）
        mockAppProvider.currentApp = FrontmostAppInfo(bundleID: "com.apple.Notes", appName: "备忘录")
        let rtfData = Data("{\\rtf1\\ansi Hello Rich}".utf8)
        let tiffData = try Self.makeSolidTIFF(width: 600, height: 300)
        mockPasteboard.simulateCopy(
            types: [.string, .rtf, .tiff],
            strings: [.string: "Hello Rich"],
            dataMap: [.rtf: rtfData, .tiff: tiffData]
        )
        XCTAssertTrue(monitor.pollIfChanged())

        // 3) 富文本（HTML）
        mockAppProvider.currentApp = FrontmostAppInfo(bundleID: "com.google.Chrome", appName: "Google Chrome")
        let htmlData = Data("<b>网页富文本内容</b>".utf8)
        mockPasteboard.simulateCopy(
            types: [.string, .html],
            strings: [.string: "网页富文本内容"],
            dataMap: [.html: htmlData]
        )
        XCTAssertTrue(monitor.pollIfChanged())

        // 4) 图片（仅提供 TIFF -> 应归一化转存 PNG 并生成最长边 400px 缩略图）
        mockAppProvider.currentApp = FrontmostAppInfo(bundleID: "com.apple.Preview", appName: "预览")
        let largeTIFF = try Self.makeSolidTIFF(width: 1000, height: 500)
        mockPasteboard.simulateCopy(
            types: [.tiff],
            dataMap: [.tiff: largeTIFF]
        )
        XCTAssertTrue(monitor.pollIfChanged())

        // 5) 文件引用（同时附带文件名纯文本与图标 TIFF，模拟 Finder 复制 -> 必须识别为 file）
        mockAppProvider.currentApp = FrontmostAppInfo(bundleID: "com.apple.finder", appName: "访达")
        let fileURL1 = URL(fileURLWithPath: "/Users/test/Documents/spec.md")
        let fileURL2 = URL(fileURLWithPath: "/Users/test/Documents/demo.png")
        mockPasteboard.simulateCopy(
            types: [.fileURL, .string, .tiff],
            strings: [.string: "spec.md\ndemo.png"],
            dataMap: [.tiff: tiffData],
            fileURLs: [fileURL1, fileURL2]
        )
        XCTAssertTrue(monitor.pollIfChanged())

        await monitor.waitForPendingSaves()

        let total = try await storage.totalCount()
        XCTAssertEqual(total, 5)

        let page = try await storage.fetchPage(limit: 10, after: nil)
        // 按 last_used_at 倒序：file -> image -> html -> rtf -> text
        XCTAssertEqual(page.items.map(\.type), [.file, .image, .richText, .richText, .text])

        // 校验文件条目
        let fileClip = try await XCTUnwrapAsync(await storage.fetchItem(id: page.items[0].id))
        XCTAssertEqual(fileClip.sourceBundleID, "com.apple.finder")
        XCTAssertEqual(fileClip.sourceAppName, "访达")
        XCTAssertEqual(fileClip.textContent, "/Users/test/Documents/spec.md\n/Users/test/Documents/demo.png")

        // 校验图片条目：TIFF 已归一化为 PNG，且生成 400×200 缩略图
        let imageClip = try await XCTUnwrapAsync(await storage.fetchItem(id: page.items[1].id))
        XCTAssertEqual(imageClip.imageWidth, 1000)
        XCTAssertEqual(imageClip.imageHeight, 500)
        XCTAssertEqual(imageClip.previewText, "图片 1000×500")
        XCTAssertTrue(imageClip.blobPath?.hasSuffix(".png") == true)
        let savedPNG = try await XCTUnwrapAsync(await storage.loadBlobData(for: imageClip))
        let pngSource = try XCTUnwrap(CGImageSourceCreateWithData(savedPNG as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(pngSource) as String?, UTType.png.identifier)

        let thumbPath = try XCTUnwrap(imageClip.thumbnailPath)
        let thumbData = try blobStore.loadThumbnail(relativePath: thumbPath)
        let thumbSource = try XCTUnwrap(CGImageSourceCreateWithData(thumbData as CFData, nil))
        let thumbProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(thumbSource, 0, nil) as? [CFString: Any])
        XCTAssertEqual(thumbProps[kCGImagePropertyPixelWidth] as? Int, 400)
        XCTAssertEqual(thumbProps[kCGImagePropertyPixelHeight] as? Int, 200)

        // 校验 HTML 与 RTF 富文本均可通过纯文本在 FTS5 中搜到
        let htmlHits = try await storage.searchFTSTrigram(term: "网页富文本", limit: 5)
        XCTAssertEqual(htmlHits.count, 1)
        let htmlClip = try await XCTUnwrapAsync(await storage.fetchItem(id: htmlHits[0].id))
        XCTAssertEqual(htmlClip.richFormat, .html)
        let loadedHTML = try await storage.loadBlobData(for: htmlClip)
        XCTAssertEqual(loadedHTML, htmlData)

        let rtfHits = try await storage.searchFTSTrigram(term: "Hello Rich", limit: 5)
        XCTAssertEqual(rtfHits.count, 1)
        let rtfClip = try await XCTUnwrapAsync(await storage.fetchItem(id: rtfHits[0].id))
        XCTAssertEqual(rtfClip.richFormat, .rtf)

        // 校验 apps 表收录了 5 个来源应用
        let apps = try await storage.fetchAppSources()
        XCTAssertEqual(apps.count, 5)
    }

    // MARK: - 2. 隐私标记过滤（Concealed / Transient / AutoGenerated）

    func testSkipsPrivacyMarkedPasteboardWithoutReadingPayload() async throws {
        let monitor = makeMonitor()

        for marker in [
            PasteboardPrivacyMarker.concealed,
            PasteboardPrivacyMarker.transient,
            PasteboardPrivacyMarker.autoGenerated
        ] {
            mockPasteboard.resetReadCounters()
            mockPasteboard.simulateCopy(
                types: [.string, marker],
                strings: [.string: "super-secret-password-123"]
            )
            XCTAssertFalse(monitor.pollIfChanged())
            // 必须在读取任何字符串/字节之前就被拦截，避免触发密码管理器延迟数据提供者
            XCTAssertEqual(mockPasteboard.payloadReadCount, 0)
        }

        await monitor.waitForPendingSaves()
        let count = try await storage.totalCount()
        XCTAssertEqual(count, 0)
    }

    // MARK: - 3. 忽略应用列表（默认 + 自定义增删与持久化）

    func testSkipsDefaultAndCustomIgnoredApps() async throws {
        let monitor = makeMonitor()

        // 验证默认忽略：1Password、Bitwarden、钥匙串访问（含大小写不敏感）
        for bundleID in [
            "com.1password.1password",
            "COM.AGILEBITS.ONEPASSWORD7",
            "com.bitwarden.desktop",
            "com.apple.keychainaccess"
        ] {
            mockAppProvider.currentApp = FrontmostAppInfo(bundleID: bundleID, appName: "Secret")
            mockPasteboard.resetReadCounters()
            mockPasteboard.setPlainText("secret-from-\(bundleID)")
            XCTAssertFalse(monitor.pollIfChanged())
            XCTAssertEqual(mockPasteboard.payloadReadCount, 0)
        }

        // 添加自定义忽略应用并验证持久化到 UserDefaults
        ignoredAppsStore.add(bundleID: "com.example.PrivateVault")
        let reloadedStore = IgnoredAppsStore(userDefaults: testDefaults)
        XCTAssertTrue(reloadedStore.isIgnored(bundleID: "com.example.PrivateVault"))

        mockAppProvider.currentApp = FrontmostAppInfo(bundleID: "com.example.PrivateVault", appName: "PrivateVault")
        mockPasteboard.setPlainText("custom-ignored-secret")
        XCTAssertFalse(monitor.pollIfChanged())

        // 移除后应恢复正常记录
        ignoredAppsStore.remove(bundleID: "com.example.PrivateVault")
        mockPasteboard.setPlainText("now-allowed-content")
        XCTAssertTrue(monitor.pollIfChanged())

        await monitor.waitForPendingSaves()
        let count = try await storage.totalCount()
        XCTAssertEqual(count, 1)
    }

    // MARK: - 4. 暂停 / 恢复开关

    func testPauseSkipsChangesAndResumeDoesNotBackfill() async throws {
        let monitor = makeMonitor()

        monitor.setPaused(true)
        XCTAssertTrue(monitor.isPaused)

        // 暂停期间复制内容并轮询 -> 不记录
        mockPasteboard.setPlainText("暂停期间复制的内容 A")
        XCTAssertFalse(monitor.pollIfChanged())

        // 暂停期间再次复制但未轮询 -> 恢复后也不应被补录
        mockPasteboard.setPlainText("暂停期间复制的内容 B")
        monitor.setPaused(false)
        XCTAssertFalse(monitor.isPaused)
        XCTAssertFalse(monitor.pollIfChanged())

        // 恢复后再发生的新复制 -> 正常记录
        mockPasteboard.setPlainText("恢复后复制的内容 C")
        XCTAssertTrue(monitor.pollIfChanged())

        await monitor.waitForPendingSaves()
        let page = try await storage.fetchPage(limit: 10, after: nil)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items[0].previewText, "恢复后复制的内容 C")
    }

    // MARK: - 5. 应用自身写入剪贴板不重复记录

    func testSelfWriteDoesNotTriggerDuplicateRecording() async throws {
        let monitor = makeMonitor()

        // 外部正常复制
        mockPasteboard.setPlainText("历史条目一")
        XCTAssertTrue(monitor.pollIfChanged())
        await monitor.waitForPendingSaves()

        let initialPage = try await storage.fetchPage(limit: 10, after: nil)
        XCTAssertEqual(initialPage.items.count, 1)
        let firstItemID = initialPage.items[0].id

        // 通过 performSelfWrite 模拟应用粘贴回写剪贴板
        monitor.performSelfWrite {
            mockPasteboard.setPlainText("历史条目一")
        }
        XCTAssertFalse(monitor.pollIfChanged())
        await monitor.waitForPendingSaves()

        // 验证没有新增记录，且 useCount 仍为 1（未被轮询重复计数）
        let itemAfterSelfWrite = try await XCTUnwrapAsync(await storage.fetchItem(id: firstItemID))
        XCTAssertEqual(itemAfterSelfWrite.useCount, 1)

        // 通过 ignoreChangeCount 方式忽略指定写入
        mockPasteboard.setPlainText("自身写入的新内容")
        monitor.ignoreChangeCount(mockPasteboard.changeCount)
        XCTAssertFalse(monitor.pollIfChanged())
        await monitor.waitForPendingSaves()
        let countAfterIgnore = try await storage.totalCount()
        XCTAssertEqual(countAfterIgnore, 1)

        // 下一次外部复制恢复正常记录
        mockPasteboard.setPlainText("外部新复制")
        XCTAssertTrue(monitor.pollIfChanged())
        await monitor.waitForPendingSaves()
        let finalCount = try await storage.totalCount()
        XCTAssertEqual(finalCount, 2)
    }

    // MARK: - 测试辅助工具

    private func XCTUnwrapAsync<T>(_ expression: @autoclosure () async throws -> T?) async throws -> T {
        guard let value = try await expression() else {
            XCTFail("Expected non-nil value")
            throw CancellationError()
        }
        return value
    }

    private static func makeSolidTIFF(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw BlobStoreError.thumbnailGenerationFailed
        }
        context.setFillColor(CGColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = context.makeImage() else {
            throw BlobStoreError.thumbnailGenerationFailed
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.tiff.identifier as CFString,
            1,
            nil
        ) else {
            throw BlobStoreError.thumbnailGenerationFailed
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw BlobStoreError.thumbnailGenerationFailed
        }
        return output as Data
    }
}

// MARK: - Mock 实现

@MainActor
private final class MockPasteboardReader: PasteboardReading {
    private(set) var changeCount: Int = 0
    private(set) var types: [NSPasteboard.PasteboardType] = []
    private var strings: [NSPasteboard.PasteboardType: String] = [:]
    private var dataMap: [NSPasteboard.PasteboardType: Data] = [:]
    private var fileURLs: [URL] = []
    private(set) var payloadReadCount: Int = 0

    func resetReadCounters() {
        payloadReadCount = 0
    }

    func setPlainText(_ text: String) {
        simulateCopy(types: [.string], strings: [.string: text])
    }

    func simulateCopy(
        types: [NSPasteboard.PasteboardType],
        strings: [NSPasteboard.PasteboardType: String] = [:],
        dataMap: [NSPasteboard.PasteboardType: Data] = [:],
        fileURLs: [URL] = []
    ) {
        changeCount += 1
        self.types = types
        self.strings = strings
        self.dataMap = dataMap
        self.fileURLs = fileURLs
    }

    func string(forType dataType: NSPasteboard.PasteboardType) -> String? {
        payloadReadCount += 1
        return strings[dataType]
    }

    func data(forType dataType: NSPasteboard.PasteboardType) -> Data? {
        payloadReadCount += 1
        return dataMap[dataType]
    }

    func readFileURLs() -> [URL] {
        payloadReadCount += 1
        return fileURLs
    }
}

@MainActor
private final class MockFrontmostAppProvider: FrontmostApplicationProviding {
    var currentApp: FrontmostAppInfo?

    init(currentApp: FrontmostAppInfo?) {
        self.currentApp = currentApp
    }

    func frontmostApplication() -> FrontmostAppInfo? {
        currentApp
    }
}
