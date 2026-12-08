// BlobStoreProtocol.swift
// 大对象与缩略图磁盘存储协议（按 hash 前两位分二级目录）

import Foundation

/// 管理 blobs/ 与 thumbnails/ 目录的协议
public protocol BlobStoreProtocol: Sendable {
    /// 将原始字节写入 blobs/<前两位>/<hash>.<ext>，返回相对 blobs/ 的路径（幂等，已存在则直接返回路径）
    func saveBlob(data: Data, hash: String, fileExtension: String) throws -> String

    /// 读取相对 blobs/ 路径对应的原始字节
    func loadBlob(relativePath: String) throws -> Data

    /// 删除相对 blobs/ 路径对应的文件（不存在时静默忽略）
    func deleteBlob(relativePath: String) throws

    /// 根据 hash 与扩展名拼出预期相对路径，若磁盘存在则返回该路径
    func existingBlobPath(hash: String, fileExtension: String) -> String?

    /// 生成图片缩略图（最长边 maxPixelSize，默认 400px）并写入 thumbnails/<前两位>/<hash>.png，返回相对 thumbnails/ 的路径
    func saveThumbnail(fromImageData data: Data, hash: String, maxPixelSize: Int) throws -> String

    /// 读取相对 thumbnails/ 路径对应的缩略图字节
    func loadThumbnail(relativePath: String) throws -> Data

    /// 删除相对 thumbnails/ 路径对应的缩略图（不存在时静默忽略）
    func deleteThumbnail(relativePath: String) throws

    /// 计算 blobs/ 目录占用的总字节数
    func totalBlobsByteSize() throws -> UInt64

    /// 计算 thumbnails/ 目录占用的总字节数
    func totalThumbnailsByteSize() throws -> UInt64
}

public extension BlobStoreProtocol {
    func saveThumbnail(fromImageData data: Data, hash: String) throws -> String {
        try saveThumbnail(fromImageData: data, hash: hash, maxPixelSize: 400)
    }
}
