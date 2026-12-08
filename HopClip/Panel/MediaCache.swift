// MediaCache.swift
// 应用图标与缩略图的轻量内存缓存（带容量上限，确保常驻内存 < 150MB）

import AppKit
import Foundation
import HopClipCore

/// 来源应用图标缓存（按 Bundle ID 缓存，避免每行重复查询 NSWorkspace）
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 100
        return cache
    }()

    private let fallbackIcon: NSImage = {
        let icon = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 20, height: 20))
        icon.size = NSSize(width: 20, height: 20)
        return icon
    }()

    func icon(forBundleID bundleID: String?) -> NSImage {
        guard let bundleID, !bundleID.isEmpty else {
            return fallbackIcon
        }
        let key = bundleID as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let resolved: NSImage
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 20, height: 20)
            resolved = icon
        } else {
            resolved = fallbackIcon
        }

        cache.setObject(resolved, forKey: key)
        return resolved
    }
}

/// 图片缩略图内存缓存（总占用上限 24MB，异步从磁盘 thumbnails/ 读取）
final class ThumbnailImageCache: @unchecked Sendable {
    private let blobStore: any BlobStoreProtocol
    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    init(blobStore: any BlobStoreProtocol) {
        self.blobStore = blobStore
    }

    /// 命中内存缓存时同步返回（供列表行零闪烁渲染）
    func cachedImage(for relativePath: String) -> NSImage? {
        cache.object(forKey: relativePath as NSString)
    }

    /// 异步从磁盘加载缩略图并写入缓存
    func loadImage(relativePath: String) async -> NSImage? {
        let key = relativePath as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let store = self.blobStore
        let decoded: (NSImage, Int)? = await Task.detached(priority: .userInitiated) {
            guard let data = try? store.loadThumbnail(relativePath: relativePath),
                  let image = NSImage(data: data) else {
                return nil
            }
            return (image, data.count)
        }.value

        guard let (image, cost) = decoded else {
            return nil
        }
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    /// 面板隐藏或内存紧张时清理缓存
    func removeAll() {
        cache.removeAllObjects()
    }
}
