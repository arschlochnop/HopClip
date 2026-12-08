// StoragePaths.swift
// 管理 HopClip 数据目录：~/Library/Application Support/HopClip/

import Foundation

/// HopClip 本地数据路径集合
public struct StoragePaths: Sendable, Equatable {
    /// 根目录（默认 ~/Library/Application Support/HopClip/）
    public let rootDirectoryURL: URL
    /// SQLite 主库文件路径（hopclip.sqlite）
    public let databaseURL: URL
    /// 大对象目录（blobs/）
    public let blobsDirectoryURL: URL
    /// 图片缩略图目录（thumbnails/）
    public let thumbnailsDirectoryURL: URL

    public init(rootDirectoryURL: URL) {
        self.rootDirectoryURL = rootDirectoryURL
        self.databaseURL = rootDirectoryURL.appendingPathComponent("hopclip.sqlite", isDirectory: false)
        self.blobsDirectoryURL = rootDirectoryURL.appendingPathComponent("blobs", isDirectory: true)
        self.thumbnailsDirectoryURL = rootDirectoryURL.appendingPathComponent("thumbnails", isDirectory: true)
    }

    /// 返回默认的 ~/Library/Application Support/HopClip/ 路径并确保目录存在
    public static func defaultPaths(fileManager: FileManager = .default) throws -> StoragePaths {
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = appSupport.appendingPathComponent("HopClip", isDirectory: true)
        let paths = StoragePaths(rootDirectoryURL: root)
        try paths.ensureDirectoriesExist(fileManager: fileManager)
        return paths
    }

    /// 确保根目录、blobs/ 和 thumbnails/ 均已创建
    public func ensureDirectoriesExist(fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: blobsDirectoryURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: thumbnailsDirectoryURL, withIntermediateDirectories: true)
    }
}
