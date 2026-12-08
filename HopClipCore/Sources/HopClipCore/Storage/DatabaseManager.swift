// DatabaseManager.swift
// 管理 GRDB DatabasePool（WAL 模式、后台并发读、连接级 PRAGMA 与自动迁移）

import Foundation
import GRDB

/// SQLite 数据库管理器（封装 GRDB DatabasePool，确保所有读写操作在后台队列执行）
public final class DatabaseManager: Sendable {
    /// GRDB 连接池（自动开启 WAL 模式，支持多读并发与单写串行）
    public let dbPool: DatabasePool
    /// 数据库文件路径
    public let databaseURL: URL

    /// 打开或创建数据库文件并执行所有未应用的迁移
    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL

        // 确保父目录存在
        let parentDir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        var configuration = Configuration()
        configuration.busyMode = .timeout(5.0)
        configuration.foreignKeysEnabled = true
        configuration.maximumReaderCount = 4
        configuration.qos = .userInitiated

        // 配置每个 SQLite 连接的性能与内存参数
        configuration.prepareDatabase { db in
            // WAL 模式下 synchronous = NORMAL 兼具崩溃安全与高写入吞吐
            try db.execute(sql: "PRAGMA synchronous = NORMAL;")
            // 约 16MB 页缓存，兼顾 100 万条搜索性能与 <150MB 常驻内存目标
            try db.execute(sql: "PRAGMA cache_size = -16000;")
            // 临时表与排序放内存
            try db.execute(sql: "PRAGMA temp_store = MEMORY;")
        }

        let pool = try DatabasePool(path: databaseURL.path, configuration: configuration)
        let migrator = DatabaseMigrations.makeMigrator()
        try migrator.migrate(pool)

        self.dbPool = pool
    }

    /// 返回当前数据库日志模式（预期为 "wal"）
    public func journalMode() async throws -> String {
        try await dbPool.read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode;") ?? ""
        }
    }

    /// 校验 FTS5 外部内容表与主表 clips 的索引一致性（不一致会抛出 SQLite 错误）
    public func verifyFTSIntegrity() async throws {
        try await dbPool.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES('integrity-check');")
        }
    }

    /// 获取数据库主文件及 WAL/SHM 附属文件占用的磁盘总字节数
    public func databaseFilesByteSize() -> UInt64 {
        let fm = FileManager.default
        let paths = [
            databaseURL.path,
            databaseURL.path + "-wal",
            databaseURL.path + "-shm"
        ]
        var total: UInt64 = 0
        for path in paths {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                total += size.uint64Value
            }
        }
        return total
    }
}
