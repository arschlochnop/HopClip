// main.swift
// HopClip 百万条模拟数据生成与性能基准测试工具（SPEC 3.2 / 5）
// 用法：cd HopClipCore && swift run -c release HopClipBenchmark [--count 1000000] [--db-dir /tmp/HopClipBench] [--reuse]

import Darwin
import Foundation
import GRDB
import HopClipCore

/// 读取当前进程真实内存占用（phys_footprint 与 RSS，单位 MB）
func currentMemoryMB() -> (physFootprintMB: Double, rssMB: Double) {
    var vmInfo = task_vm_info_data_t()
    var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let vmResult = withUnsafeMutablePointer(to: &vmInfo) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
        }
    }

    var basicInfo = mach_task_basic_info()
    var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<natural_t>.stride)
    let basicResult = withUnsafeMutablePointer(to: &basicInfo) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &basicCount)
        }
    }

    let physMB = vmResult == KERN_SUCCESS ? Double(vmInfo.phys_footprint) / (1024 * 1024) : -1
    let rssMB = basicResult == KERN_SUCCESS ? Double(basicInfo.resident_size) / (1024 * 1024) : -1
    return (physMB, rssMB)
}

/// 简易确定性伪随机数发生器（SplitMix64），保证每次压测数据完全可复现
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }

    mutating func nextInt(_ upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }
}

/// 批量生成 100 万条中英文混合、长短不一的模拟剪贴板数据
enum BenchmarkDataGenerator {
    static let sampleApps: [(bundleID: String, appName: String)] = [
        ("com.google.Chrome", "Google Chrome"),
        ("com.apple.dt.Xcode", "Xcode"),
        ("com.apple.Terminal", "Terminal"),
        ("com.apple.Notes", "备忘录"),
        ("com.apple.Safari", "Safari"),
        ("com.apple.finder", "访达"),
        ("com.microsoft.VSCode", "Visual Studio Code"),
        ("com.tinyspeck.slackmacgap", "Slack")
    ]

    static let zhSnippets: [String] = [
        "分布式微服务架构设计中的事务一致性与最终一致性权衡",
        "本地剪贴板历史管理器支持永久存储与全量毫秒级检索",
        "数据库索引优化指南：复合索引最左前缀与覆盖索引分析",
        "系统配置更新完成，已同步生产集群节点路由表",
        "前端渲染性能优化：虚拟滚动列表与内存缓存回收策略",
        "网络请求超时排查记录：检查连接池上限与 DNS 缓存",
        "日常开发备忘：发布前执行全量回归测试并检查日志级别",
        "接口鉴权中间件改造方案：刷新令牌轮换与黑名单机制",
        "移动端与桌面端跨平台同步协议草案及冲突合并规则",
        "用户反馈整理：快捷键呼出速度与多显示器光标跟随体验"
    ]

    static let enSnippets: [String] = [
        "https://github.com/groue/GRDB.swift/blob/master/Documentation/DemoApps.md",
        "git rebase -i HEAD~5 && swift test --parallel",
        "SELECT id, preview_text FROM clips WHERE is_pinned = 1 ORDER BY last_used_at DESC LIMIT 50;",
        "NSVisualEffectView material=.hudWindow cornerRadius=12 nonactivatingPanel",
        "Error: connection reset by peer while reading response body from upstream gateway",
        "export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer",
        "struct KeysetCursor: Hashable, Sendable { let isPinned: Bool; let lastUsedAt: Double; let id: Int64 }",
        "curl -sS -H 'Authorization: Bearer token' https://api.example.com/v2/items?limit=50",
        "xcodebuild -project HopClip.xcodeproj -scheme HopClip -configuration Release build",
        "Benchmark summary: p50=4.2ms p95=12.8ms memory=48MB wal_mode=enabled"
    ]

    static func seedIfNeeded(
        dbManager: DatabaseManager,
        targetCount: Int,
        forceRebuild: Bool
    ) async throws -> TimeInterval {
        let existingCount = try await dbManager.dbPool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clips") ?? 0
        }
        if !forceRebuild && existingCount == targetCount {
            print("复用已有基准数据库（\(existingCount.formatted()) 条记录）。")
            return 0
        }

        let start = CFAbsoluteTimeGetCurrent()
        print("开始生成并灌入 \(targetCount.formatted()) 条模拟数据（中英文混合、长短不一）…")

        // 先清空旧数据并临时移除 FTS 触发器，批量写入后一次性重建索引，随后恢复原触发器并做 integrity-check
        try await dbManager.dbPool.write { db in
            try db.execute(sql: "DROP TRIGGER IF EXISTS clips_ai;")
            try db.execute(sql: "DROP TRIGGER IF EXISTS clips_ad;")
            try db.execute(sql: "DROP TRIGGER IF EXISTS clips_au;")
            try db.execute(sql: "DROP TRIGGER IF EXISTS clips_cjk_ad;")
            try db.execute(sql: "DELETE FROM clips;")
            try db.execute(sql: "DELETE FROM apps;")
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES('delete-all');")
            try db.execute(sql: "INSERT INTO clips_cjk_fts(clips_cjk_fts) VALUES('delete-all');")
        }

        let baseTimestamp: TimeInterval = 1_700_000_000
        let batchSize = 25_000
        var rng = SplitMix64(seed: 20261208)

        // 记录来源应用到 apps 表
        try await dbManager.dbPool.write { db in
            for (idx, app) in sampleApps.enumerated() {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO apps (bundle_id, app_name, last_seen_at) VALUES (?, ?, ?)",
                    arguments: [app.bundleID, app.appName, baseTimestamp + Double(targetCount) - Double(idx)]
                )
            }
        }

        var inserted = 0
        while inserted < targetCount {
            let currentBatch = min(batchSize, targetCount - inserted)
            let batchStart = inserted

            // 先在事务外生成本批行数据与 CJK 二元切分词，既消除闭包捕获警告又缩短 SQLite 写锁持有时间
            var batchRows: [(built: BuiltRow, hash: String, timestamp: TimeInterval, cjkTokens: String)] = []
            batchRows.reserveCapacity(currentBatch)
            for offset in 0..<currentBatch {
                let rowIndex = batchStart + offset
                let timestamp = baseTimestamp + Double(rowIndex) * 1.5
                let app = sampleApps[rng.nextInt(sampleApps.count)]
                let hash = String(format: "%016llx%016llx%016llx%016llx",
                                  UInt64(rowIndex), rng.next(), rng.next(), rng.next())
                let built = buildRow(
                    rowIndex: rowIndex,
                    targetCount: targetCount,
                    defaultApp: app,
                    rng: &rng
                )
                let cjkTokens = built.textContent.map { CJKTokenizer.bigramDocument(from: $0) } ?? ""
                batchRows.append((built, hash, timestamp, cjkTokens))
            }

            let immutableBatch = batchRows
            try await dbManager.dbPool.write { db in
                let clipStmt = try db.makeStatement(sql: """
                    INSERT INTO clips (
                        type, text_content, preview_text, content_hash,
                        source_bundle_id, source_app_name,
                        created_at, last_used_at, use_count, is_pinned,
                        byte_size, char_count, blob_path, rich_format,
                        thumbnail_path, image_width, image_height
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """)
                let cjkStmt = try db.makeStatement(
                    sql: "INSERT INTO clips_cjk_fts(rowid, cjk_tokens) VALUES (?, ?)"
                )

                for entry in immutableBatch {
                    let built = entry.built
                    try clipStmt.execute(arguments: [
                        built.type,
                        built.textContent,
                        built.previewText,
                        entry.hash,
                        built.bundleID,
                        built.appName,
                        entry.timestamp,
                        entry.timestamp,
                        built.useCount,
                        built.isPinned ? 1 : 0,
                        built.byteSize,
                        built.charCount,
                        built.blobPath,
                        built.richFormat,
                        built.thumbnailPath,
                        built.imageWidth,
                        built.imageHeight
                    ])
                    if !entry.cjkTokens.isEmpty {
                        try cjkStmt.execute(arguments: [db.lastInsertedRowID, entry.cjkTokens])
                    }
                }
            }

            inserted += currentBatch
            if inserted % 200_000 == 0 || inserted == targetCount {
                let elapsed = CFAbsoluteTimeGetCurrent() - start
                print("  已写入 \(inserted.formatted()) / \(targetCount.formatted()) 条（\(String(format: "%.1f", elapsed))s）")
            }
        }

        print("正在构建 FTS5 trigram 全文索引并恢复触发器…")
        let ftsStart = CFAbsoluteTimeGetCurrent()
        try await dbManager.dbPool.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES('rebuild');")
            try db.execute(sql: """
                CREATE TRIGGER clips_ai AFTER INSERT ON clips
                BEGIN
                    INSERT INTO clips_fts(rowid, text_content)
                    VALUES (NEW.id, NEW.text_content);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER clips_ad AFTER DELETE ON clips
                BEGIN
                    INSERT INTO clips_fts(clips_fts, rowid, text_content)
                    VALUES ('delete', OLD.id, OLD.text_content);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER clips_au AFTER UPDATE OF text_content ON clips
                BEGIN
                    INSERT INTO clips_fts(clips_fts, rowid, text_content)
                    VALUES ('delete', OLD.id, OLD.text_content);
                    INSERT INTO clips_fts(rowid, text_content)
                    VALUES (NEW.id, NEW.text_content);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER clips_cjk_ad AFTER DELETE ON clips
                BEGIN
                    DELETE FROM clips_cjk_fts WHERE rowid = OLD.id;
                END;
                """)
            try db.execute(sql: "ANALYZE;")
        }
        try await dbManager.dbPool.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
        }

        let ftsElapsed = CFAbsoluteTimeGetCurrent() - ftsStart
        let totalElapsed = CFAbsoluteTimeGetCurrent() - start
        print("FTS5 重建耗时 \(String(format: "%.1f", ftsElapsed))s，总灌入耗时 \(String(format: "%.1f", totalElapsed))s。")

        try await dbManager.verifyFTSIntegrity()
        return totalElapsed
    }

    private struct BuiltRow {
        let type: String
        let textContent: String?
        let previewText: String
        let bundleID: String
        let appName: String
        let useCount: Int
        let isPinned: Bool
        let byteSize: Int
        let charCount: Int?
        let blobPath: String?
        let richFormat: String?
        let thumbnailPath: String?
        let imageWidth: Int?
        let imageHeight: Int?
    }

    private static func buildRow(
        rowIndex: Int,
        targetCount: Int,
        defaultApp: (bundleID: String, appName: String),
        rng: inout SplitMix64
    ) -> BuiltRow {
        // 探针 1：最坏情况 2 字中文词 "貔貅" —— 全库 100 万条中仅出现 1 次，且位于最老位置（row #10）！
        if rowIndex == 10 {
            let text = "古代瑞兽貔貅雕像摄影资料链接 https://example.com/archive/10"
            return BuiltRow(
                type: "text", textContent: text, previewText: text,
                bundleID: "com.google.Chrome", appName: "Google Chrome",
                useCount: 1, isPinned: false, byteSize: text.utf8.count, charCount: text.count,
                blobPath: nil, richFormat: nil, thumbnailPath: nil, imageWidth: nil, imageHeight: nil
            )
        }

        // 探针 2：低频 ≥3 字中文词 "量子纠缠实验报告" —— 仅 3 条，位于极早期
        if rowIndex == 25 || rowIndex == 1_200 || rowIndex == 5_000 {
            let text = "2026 季度量子纠缠实验报告 #\(rowIndex) - 光子偏振态数据归档"
            return BuiltRow(
                type: "text", textContent: text, previewText: text,
                bundleID: "com.apple.Notes", appName: "备忘录",
                useCount: 2, isPinned: false, byteSize: text.utf8.count, charCount: text.count,
                blobPath: nil, richFormat: nil, thumbnailPath: nil, imageWidth: nil, imageHeight: nil
            )
        }

        // 探针 3：精确英文低频词 "SQLiteConnectionPool"
        if rowIndex == 42 || rowIndex == 500_000 {
            let text = "final class SQLiteConnectionPool: Sendable { // pool #\(rowIndex) }"
            return BuiltRow(
                type: "text", textContent: text, previewText: text,
                bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                useCount: 3, isPinned: false, byteSize: text.utf8.count, charCount: text.count,
                blobPath: nil, richFormat: nil, thumbnailPath: nil, imageWidth: nil, imageHeight: nil
            )
        }

        // 探针 4：置顶项（约 100 条分散在不同年代）
        let isPinned = (rowIndex > 100) && (rowIndex % max(1, targetCount / 100) == 0)
        if isPinned {
            let text = "置顶关键配置清单 #\(rowIndex)：生产环境只读账号与运维跳转入口"
            return BuiltRow(
                type: "text", textContent: text, previewText: text,
                bundleID: defaultApp.bundleID, appName: defaultApp.appName,
                useCount: 5, isPinned: true, byteSize: text.utf8.count, charCount: text.count,
                blobPath: nil, richFormat: nil, thumbnailPath: nil, imageWidth: nil, imageHeight: nil
            )
        }

        let bucket = rng.nextInt(100)

        // 5% 图片元数据
        if bucket < 5 {
            let w = 1280 + rng.nextInt(1280)
            let h = 720 + rng.nextInt(720)
            return BuiltRow(
                type: "image", textContent: nil, previewText: "图片 \(w)×\(h)",
                bundleID: defaultApp.bundleID, appName: defaultApp.appName,
                useCount: 1, isPinned: false, byteSize: 120_000 + rng.nextInt(300_000), charCount: nil,
                blobPath: "00/mock_\(rowIndex).png", richFormat: nil,
                thumbnailPath: "00/mock_\(rowIndex).png", imageWidth: w, imageHeight: h
            )
        }

        // 5% 文件引用
        if bucket < 10 {
            let path = "/Users/demo/Projects/module_\(rowIndex % 500)/file_\(rowIndex).swift"
            return BuiltRow(
                type: "file", textContent: path, previewText: "file_\(rowIndex).swift",
                bundleID: "com.apple.finder", appName: "访达",
                useCount: 1, isPinned: false, byteSize: path.utf8.count, charCount: path.count,
                blobPath: nil, richFormat: nil, thumbnailPath: nil, imageWidth: nil, imageHeight: nil
            )
        }

        // 12% 富文本，78% 纯文本；长度长短不一（短 30~80 字符，中 120~300 字符，长 600~1200 字符）
        let isRich = bucket < 22
        let zh = zhSnippets[rng.nextInt(zhSnippets.count)]
        let en = enSnippets[rng.nextInt(enSnippets.count)]

        let lengthRoll = rng.nextInt(100)
        let text: String
        if lengthRoll < 60 {
            // 短条目
            text = "[\(rowIndex)] \(zh) | \(en)"
        } else if lengthRoll < 90 {
            // 中等条目
            let zh2 = zhSnippets[rng.nextInt(zhSnippets.count)]
            text = "[\(rowIndex)] \(zh)\n\(en)\n补充说明：\(zh2) (tag=\(rowIndex % 997))"
        } else {
            // 长条目（模拟粘贴代码/文档/日志段落）
            let zh2 = zhSnippets[rng.nextInt(zhSnippets.count)]
            let en2 = enSnippets[rng.nextInt(enSnippets.count)]
            text = """
            [\(rowIndex)] \(zh)
            \(en)
            Detail: \(zh2)
            Trace: \(en2)
            Payload: \(String(repeating: "log_entry_\(rowIndex % 100) ", count: 16))
            """
        }

        let preview = String(text.prefix(120)).replacingOccurrences(of: "\n", with: " ")
        return BuiltRow(
            type: isRich ? "rich_text" : "text",
            textContent: text,
            previewText: preview,
            bundleID: defaultApp.bundleID,
            appName: defaultApp.appName,
            useCount: 1 + rng.nextInt(4),
            isPinned: false,
            byteSize: text.utf8.count,
            charCount: text.count,
            blobPath: isRich ? "00/mock_\(rowIndex).rtf" : nil,
            richFormat: isRich ? "rtf" : nil,
            thumbnailPath: nil,
            imageWidth: nil,
            imageHeight: nil
        )
    }
}

struct BenchmarkCase {
    let label: String
    let query: String
    let measureCount: Bool
}

@main
struct HopClipBenchmarkRunner {
    static func main() async throws {
        let args = CommandLine.arguments
        var targetCount = 1_000_000
        var dbDirPath = FileManager.default.currentDirectoryPath + "/.build/benchmark-1m"
        var reuseExisting = false

        var idx = 1
        while idx < args.count {
            switch args[idx] {
            case "--count":
                if idx + 1 < args.count, let parsed = Int(args[idx + 1]) {
                    targetCount = parsed
                    idx += 1
                }
            case "--db-dir":
                if idx + 1 < args.count {
                    dbDirPath = args[idx + 1]
                    idx += 1
                }
            case "--reuse":
                reuseExisting = true
            default:
                break
            }
            idx += 1
        }

        let dbDirURL = URL(fileURLWithPath: dbDirPath, isDirectory: true)
        let paths = StoragePaths(rootDirectoryURL: dbDirURL)
        try paths.ensureDirectoriesExist()

        print("=== HopClip 性能基准测试 ===")
        print("数据目录：\(dbDirURL.path)")
        print("目标记录数：\(targetCount.formatted())")

        let dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
        let blobStore = try BlobStore(
            blobsDirectoryURL: paths.blobsDirectoryURL,
            thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
        )
        let storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)
        let searchService = SQLiteSearchService(databaseManager: dbManager)

        _ = try await BenchmarkDataGenerator.seedIfNeeded(
            dbManager: dbManager,
            targetCount: targetCount,
            forceRebuild: !reuseExisting
        )

        let dbSizeBytes = dbManager.databaseFilesByteSize()
        let dbSizeMB = Double(dbSizeBytes) / (1024 * 1024)
        let memBefore = currentMemoryMB()

        print("\n--- 1. 数据库体积与初始内存 ---")
        print(String(format: "数据库体积（含 WAL/SHM）：%.2f MB（%llu 字节）", dbSizeMB, dbSizeBytes))
        print(String(format: "初始内存：phys_footprint = %.2f MB | RSS = %.2f MB", memBefore.physFootprintMB, memBefore.rssMB))

        // 2. 面板唤出耗时模拟（首屏 50 条 Keyset 查询 + 首条详情加载 + 异步封顶计数）
        print("\n--- 2. 面板唤出与 Keyset 翻页耗时（目标 < 100ms） ---")
        var wakeLatencies: [Double] = []
        for _ in 0..<5 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let page = try await searchService.search(rawText: "", limit: 50)
            if let first = page.items.first {
                _ = try await storage.fetchItem(id: first.id)
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1_000
            wakeLatencies.append(elapsedMs)
        }
        let sortedWake = wakeLatencies.sorted()
        print(String(format: "首屏 50 条 + 首项预览：cold=%.2fms | median=%.2fms | max=%.2fms",
                     wakeLatencies[0], sortedWake[sortedWake.count / 2], sortedWake.last!))

        // 连续 Keyset 翻页 5 页
        let pageStart = CFAbsoluteTimeGetCurrent()
        var cursor: KeysetCursor? = nil
        var pagedTotal = 0
        for _ in 0..<5 {
            let p = try await storage.fetchPage(limit: 50, after: cursor)
            pagedTotal += p.items.count
            cursor = p.nextCursor
        }
        let page5Ms = (CFAbsoluteTimeGetCurrent() - pageStart) * 1_000
        print(String(format: "连续 Keyset 翻 5 页（%d 条）：总计 %.2fms（平均 %.2fms/页）", pagedTotal, page5Ms, page5Ms / 5.0))

        // 3. 搜索性能基准（目标 < 50ms）
        let cases: [BenchmarkCase] = [
            BenchmarkCase(label: "≥3字 低频中文（最老1%，3条）", query: "量子纠缠实验报告", measureCount: true),
            BenchmarkCase(label: "≥3字 高频中文（~10万+条）", query: "剪贴板", measureCount: true),
            BenchmarkCase(label: "≥3字 高频英文（~10万+条）", query: "https://", measureCount: true),
            BenchmarkCase(label: "≥3字 精确英文（2条）", query: "SQLiteConnectionPool", measureCount: true),
            BenchmarkCase(label: "多词 AND（3字+3字）", query: "分布式 数据库", measureCount: true),
            BenchmarkCase(label: "多词 AND（3字+2字）", query: "分布式 事务", measureCount: true),
            BenchmarkCase(label: "2字 高频中文（均匀分布）", query: "系统", measureCount: true),
            BenchmarkCase(label: "2字 最坏情况 A（全库仅1条且最老）", query: "貔貅", measureCount: true),
            BenchmarkCase(label: "2字 最坏情况 B（全库0条命中）", query: "饕餮", measureCount: true),
            BenchmarkCase(label: "1字 高频中文", query: "数", measureCount: false),
            BenchmarkCase(label: "过滤 app:chrome + 3字词", query: "app:chrome 分布式", measureCount: true),
            BenchmarkCase(label: "过滤 type:rich + 4字词", query: "type:rich 架构设计", measureCount: true),
            BenchmarkCase(label: "过滤 pinned: + 4字词", query: "pinned: 关键配置", measureCount: true),
            BenchmarkCase(label: "过滤 app:xcode + type:text", query: "app:xcode type:text", measureCount: true),
            BenchmarkCase(label: "过滤 app:chrome + 最坏2字词", query: "app:chrome 貔貅", measureCount: true),
            BenchmarkCase(label: "过滤 pinned:（纯置顶）", query: "pinned:", measureCount: true)
        ]

        print("\n--- 3. 全量搜索耗时（100 万条，目标 < 50ms） ---")
        for testCase in cases {
            var durations: [Double] = []
            var hitCount = 0
            let parsed = searchService.parseQuery(testCase.query)
            for _ in 0..<5 {
                let t0 = CFAbsoluteTimeGetCurrent()
                let page = try await searchService.search(query: parsed, limit: 50, after: nil)
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1_000
                durations.append(ms)
                hitCount = page.items.count
            }
            let sorted = durations.sorted()
            let cold = durations[0]
            let median = sorted[sorted.count / 2]
            let maxMs = sorted.last!

            var countSuffix = ""
            if testCase.measureCount {
                let ct0 = CFAbsoluteTimeGetCurrent()
                let countResult = try await searchService.count(query: parsed, cap: 10_000)
                let cms = (CFAbsoluteTimeGetCurrent() - ct0) * 1_000
                countSuffix = String(format: " | count=%@ (%.2fms)", countResult.displayText, cms)
            }

            let status = median < 50.0 ? "PASS" : "SLOW (>50ms)"
            print(String(
                format: "[%-12@] %-28@ | query=%-22@ | hits=%2d | cold=%6.2fms median=%6.2fms max=%6.2fms%@",
                status, testCase.label, testCase.query, hitCount, cold, median, maxMs, countSuffix
            ))
        }

        let memAfter = currentMemoryMB()
        print("\n--- 4. 压测后内存占用（目标 < 150MB） ---")
        print(String(format: "phys_footprint = %.2f MB | RSS = %.2f MB", memAfter.physFootprintMB, memAfter.rssMB))
    }
}
