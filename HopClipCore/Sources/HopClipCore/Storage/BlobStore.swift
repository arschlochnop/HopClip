// BlobStore.swift
// 大对象与图片缩略图磁盘存储（按 SHA-256 前两位分二级目录）

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// BlobStore 错误类型
public enum BlobStoreError: Error, LocalizedError, Equatable {
    case invalidHash(String)
    case invalidRelativePath(String)
    case thumbnailGenerationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidHash(let hash):
            return "无效的内容哈希：\(hash)"
        case .invalidRelativePath(let path):
            return "无效的相对路径：\(path)"
        case .thumbnailGenerationFailed:
            return "无法从图片数据生成缩略图"
        }
    }
}

/// 磁盘大对象与缩略图存储器，按 hash 前两位拆分子目录（例如 blobs/ab/abcdef...png）
public final class BlobStore: BlobStoreProtocol, Sendable {
    public let blobsDirectoryURL: URL
    public let thumbnailsDirectoryURL: URL

    public init(blobsDirectoryURL: URL, thumbnailsDirectoryURL: URL) throws {
        self.blobsDirectoryURL = blobsDirectoryURL
        self.thumbnailsDirectoryURL = thumbnailsDirectoryURL
        let fm = FileManager.default
        try fm.createDirectory(at: blobsDirectoryURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: thumbnailsDirectoryURL, withIntermediateDirectories: true)
    }

    /// 构造相对路径：<前两位>/<hash>.<ext>
    public static func makeRelativePath(hash: String, fileExtension: String) throws -> String {
        let normalizedHash = hash.lowercased()
        guard normalizedHash.count >= 2,
              normalizedHash.allSatisfy({ $0.isHexDigit }) else {
            throw BlobStoreError.invalidHash(hash)
        }
        let prefix = String(normalizedHash.prefix(2))
        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if cleanExt.isEmpty {
            return "\(prefix)/\(normalizedHash)"
        }
        return "\(prefix)/\(normalizedHash).\(cleanExt)"
    }

    public func saveBlob(data: Data, hash: String, fileExtension: String) throws -> String {
        let relativePath = try Self.makeRelativePath(hash: hash, fileExtension: fileExtension)
        let targetURL = try resolvedURL(base: blobsDirectoryURL, relativePath: relativePath)
        let fm = FileManager.default

        // 按内容哈希命名具备幂等性，已存在则跳过重复写盘
        if fm.fileExists(atPath: targetURL.path) {
            return relativePath
        }

        let subdir = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
        try data.write(to: targetURL, options: .atomic)
        return relativePath
    }

    public func loadBlob(relativePath: String) throws -> Data {
        let targetURL = try resolvedURL(base: blobsDirectoryURL, relativePath: relativePath)
        return try Data(contentsOf: targetURL)
    }

    public func deleteBlob(relativePath: String) throws {
        let targetURL = try resolvedURL(base: blobsDirectoryURL, relativePath: relativePath)
        let fm = FileManager.default
        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
    }

    public func existingBlobPath(hash: String, fileExtension: String) -> String? {
        guard let relativePath = try? Self.makeRelativePath(hash: hash, fileExtension: fileExtension),
              let targetURL = try? resolvedURL(base: blobsDirectoryURL, relativePath: relativePath),
              FileManager.default.fileExists(atPath: targetURL.path) else {
            return nil
        }
        return relativePath
    }

    public func saveThumbnail(fromImageData data: Data, hash: String, maxPixelSize: Int = 400) throws -> String {
        let relativePath = try Self.makeRelativePath(hash: hash, fileExtension: "png")
        let targetURL = try resolvedURL(base: thumbnailsDirectoryURL, relativePath: relativePath)
        let fm = FileManager.default

        if fm.fileExists(atPath: targetURL.path) {
            return relativePath
        }

        let thumbnailData = try Self.generatePNGThumbnail(from: data, maxPixelSize: maxPixelSize)
        let subdir = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
        try thumbnailData.write(to: targetURL, options: .atomic)
        return relativePath
    }

    public func loadThumbnail(relativePath: String) throws -> Data {
        let targetURL = try resolvedURL(base: thumbnailsDirectoryURL, relativePath: relativePath)
        return try Data(contentsOf: targetURL)
    }

    public func deleteThumbnail(relativePath: String) throws {
        let targetURL = try resolvedURL(base: thumbnailsDirectoryURL, relativePath: relativePath)
        let fm = FileManager.default
        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
    }

    public func totalBlobsByteSize() throws -> UInt64 {
        try directoryByteSize(at: blobsDirectoryURL)
    }

    public func totalThumbnailsByteSize() throws -> UInt64 {
        try directoryByteSize(at: thumbnailsDirectoryURL)
    }

    // MARK: - 内部工具方法

    /// 防止路径穿越，确保拼接后的文件严格落在目标基目录内
    private func resolvedURL(base: URL, relativePath: String) throws -> URL {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("..") else {
            throw BlobStoreError.invalidRelativePath(relativePath)
        }
        let standardizedBase = base.standardizedFileURL
        let candidate = standardizedBase.appendingPathComponent(relativePath).standardizedFileURL
        guard candidate.path.hasPrefix(standardizedBase.path + "/") else {
            throw BlobStoreError.invalidRelativePath(relativePath)
        }
        return candidate
    }

    /// 使用 ImageIO 下采样生成 PNG 缩略图（避免将整张原图解码进内存）
    private static func generatePNGThumbnail(from data: Data, maxPixelSize: Int) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw BlobStoreError.thumbnailGenerationFailed
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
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
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw BlobStoreError.thumbnailGenerationFailed
        }
        return output as Data
    }

    private func directoryByteSize(at url: URL) throws -> UInt64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }

        var total: UInt64 = 0
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values.isRegularFile == true, let size = values.fileSize {
                total += UInt64(size)
            }
        }
        return total
    }
}
