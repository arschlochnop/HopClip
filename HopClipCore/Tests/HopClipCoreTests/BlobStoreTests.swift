// BlobStoreTests.swift
// 测试 BlobStore 二级目录分片存储、安全路径校验与图片缩略图生成

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HopClipCore

final class BlobStoreTests: XCTestCase {
    private var tempDir: URL!
    private var blobStore: BlobStore!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HopClipBlobStoreTests-\(UUID().uuidString)", isDirectory: true)
        let paths = StoragePaths(rootDirectoryURL: tempDir)
        try paths.ensureDirectoriesExist()
        blobStore = try BlobStore(
            blobsDirectoryURL: paths.blobsDirectoryURL,
            thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
        )
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    /// 验证按 hash 前两位生成二级目录相对路径，读写与删除工作正常
    func testSaveLoadDeleteTwoLevelSharding() throws {
        let payload = Data("HopClip 二级目录大对象测试数据".utf8)
        let hash = ContentProcessing.sha256Hex(of: payload)
        let expectedPrefix = String(hash.prefix(2))

        let relativePath = try blobStore.saveBlob(data: payload, hash: hash, fileExtension: "txt")
        XCTAssertEqual(relativePath, "\(expectedPrefix)/\(hash).txt")

        // 校验磁盘二级目录结构存在
        let diskURL = blobStore.blobsDirectoryURL.appendingPathComponent(relativePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: diskURL.path))

        // 幂等重复写入应返回相同路径
        let secondPath = try blobStore.saveBlob(data: payload, hash: hash, fileExtension: "txt")
        XCTAssertEqual(secondPath, relativePath)

        // 读取字节完全一致
        let loaded = try blobStore.loadBlob(relativePath: relativePath)
        XCTAssertEqual(loaded, payload)
        XCTAssertEqual(try blobStore.totalBlobsByteSize(), UInt64(payload.count))

        // 删除后磁盘文件消失
        try blobStore.deleteBlob(relativePath: relativePath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: diskURL.path))
        XCTAssertEqual(try blobStore.totalBlobsByteSize(), 0)
    }

    /// 验证非法 hash 与路径穿越被拒绝
    func testRejectsInvalidHashAndPathTraversal() {
        XCTAssertThrowsError(try BlobStore.makeRelativePath(hash: "z", fileExtension: "txt"))
        XCTAssertThrowsError(try BlobStore.makeRelativePath(hash: "not-a-hex-hash", fileExtension: "txt"))
        XCTAssertThrowsError(try blobStore.loadBlob(relativePath: "../secret.txt"))
        XCTAssertThrowsError(try blobStore.loadBlob(relativePath: "/etc/passwd"))
    }

    /// 验证 800×600 PNG 生成缩略图后最长边严格为 400px（400×300）
    func testThumbnailGenerationCapsLongestEdgeTo400() throws {
        let pngData = try Self.makeSolidPNG(width: 800, height: 600)
        let hash = ContentProcessing.sha256Hex(of: pngData)

        let thumbRelativePath = try blobStore.saveThumbnail(fromImageData: pngData, hash: hash)
        XCTAssertTrue(thumbRelativePath.hasPrefix("\(hash.prefix(2))/"))
        XCTAssertTrue(thumbRelativePath.hasSuffix(".png"))

        let thumbData = try blobStore.loadThumbnail(relativePath: thumbRelativePath)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(thumbData as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let thumbWidth = try XCTUnwrap(props[kCGImagePropertyPixelWidth] as? Int)
        let thumbHeight = try XCTUnwrap(props[kCGImagePropertyPixelHeight] as? Int)

        XCTAssertEqual(thumbWidth, 400)
        XCTAssertEqual(thumbHeight, 300)
    }

    /// 生成指定尺寸的纯色 PNG 测试图
    static func makeSolidPNG(width: Int, height: Int) throws -> Data {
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
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw BlobStoreError.thumbnailGenerationFailed
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw BlobStoreError.thumbnailGenerationFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw BlobStoreError.thumbnailGenerationFailed
        }
        return output as Data
    }
}
