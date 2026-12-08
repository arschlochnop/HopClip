// MigrationV1.swift
// 数据库 v1 初始迁移：clips 主表、apps 来源应用表、索引、FTS5 trigram 虚拟表与同步触发器

import Foundation
import GRDB

/// 数据库迁移注册器，由 GRDB DatabaseMigrator 统一管理版本升级
public enum DatabaseMigrations {
    /// 构建包含所有已发布版本的 DatabaseMigrator
    public static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        // 开发与测试阶段若修改未发布迁移，可在调试时快速发现不一致
        #if DEBUG
        migrator.eraseDatabaseOnSchemaChange = false
        #endif

        registerV1(in: &migrator)
        registerV2(in: &migrator)
        registerV3(in: &migrator)
        return migrator
    }

    /// v1：创建 clips、apps、核心索引、clips_fts（trigram）以及自动同步触发器
    private static func registerV1(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1_initial_schema") { db in
            // 1. 主表 clips
            try db.execute(sql: """
                CREATE TABLE clips (
                    id               INTEGER PRIMARY KEY AUTOINCREMENT,
                    type             TEXT NOT NULL CHECK (type IN ('text', 'rich_text', 'image', 'file')),
                    text_content     TEXT,
                    preview_text     TEXT NOT NULL DEFAULT '',
                    content_hash     TEXT NOT NULL UNIQUE,
                    source_bundle_id TEXT,
                    source_app_name  TEXT,
                    created_at       REAL NOT NULL,
                    last_used_at     REAL NOT NULL,
                    use_count        INTEGER NOT NULL DEFAULT 1,
                    is_pinned        INTEGER NOT NULL DEFAULT 0,
                    byte_size        INTEGER NOT NULL DEFAULT 0,
                    char_count       INTEGER,
                    blob_path        TEXT,
                    rich_format      TEXT CHECK (rich_format IS NULL OR rich_format IN ('rtf', 'html')),
                    thumbnail_path   TEXT,
                    image_width      INTEGER,
                    image_height     INTEGER
                );
                """)

            // 2. 去重来源应用表 apps：用于 app: 子串过滤先匹配出 bundle_id 列表，再用 IN 走组合索引
            try db.execute(sql: """
                CREATE TABLE apps (
                    bundle_id    TEXT PRIMARY KEY,
                    app_name     TEXT NOT NULL,
                    last_seen_at REAL NOT NULL
                );
                """)

            // 3. 核心索引
            // 主列表 Keyset 分页排序索引（置顶优先 + 最近使用倒序 + id 倒序）
            try db.execute(sql: """
                CREATE INDEX idx_clips_list_order
                    ON clips (is_pinned DESC, last_used_at DESC, id DESC);
                """)

            // 1~2 字符 LIKE 倒序早停扫描 & 按保留时间清理策略
            try db.execute(sql: """
                CREATE INDEX idx_clips_last_used_at
                    ON clips (last_used_at DESC, id DESC);
                """)

            // type: 过滤加速索引
            try db.execute(sql: """
                CREATE INDEX idx_clips_type_order
                    ON clips (type, is_pinned DESC, last_used_at DESC, id DESC);
                """)

            // app: 过滤配合 apps 表解析出的 bundle_id IN (...) 走等值组合索引
            try db.execute(sql: """
                CREATE INDEX idx_clips_source_bundle_order
                    ON clips (source_bundle_id, is_pinned DESC, last_used_at DESC, id DESC);
                """)

            // 4. FTS5 外部内容虚拟表（External Content Table，不重复存储正文以节省空间）
            // 使用 trigram 分词器 + case_sensitive=0，支持中文及任意 >=3 字符子串搜索
            try db.execute(sql: """
                CREATE VIRTUAL TABLE clips_fts USING fts5(
                    text_content,
                    content='clips',
                    content_rowid='id',
                    tokenize='trigram case_sensitive 0'
                );
                """)

            // 5. FTS5 同步触发器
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

            // 关键优化：限定 OF text_content，避免更新 last_used_at / use_count / is_pinned 时触发 FTS5 重建
            try db.execute(sql: """
                CREATE TRIGGER clips_au AFTER UPDATE OF text_content ON clips
                BEGIN
                    INSERT INTO clips_fts(clips_fts, rowid, text_content)
                    VALUES ('delete', OLD.id, OLD.text_content);
                    INSERT INTO clips_fts(rowid, text_content)
                    VALUES (NEW.id, NEW.text_content);
                END;
                """)
        }
    }

    /// v2：新增 CJK 二元切分无内容 FTS5 索引（content='', contentless_delete=1, detail=none），
    /// 解决百万条记录下低频/不存在的 2 字中文词全表 LIKE 扫描超时问题，同时大幅节省索引体积
    private static func registerV2(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v2_cjk_bigram_fts") { db in
            try db.execute(sql: """
                CREATE VIRTUAL TABLE clips_cjk_fts USING fts5(
                    cjk_tokens,
                    content='',
                    contentless_delete=1,
                    detail=none,
                    tokenize='unicode61'
                );
                """)

            // 删除 clips 记录时自动同步清理 clips_cjk_fts（依赖 SQLite 3.43+ contentless_delete=1）
            try db.execute(sql: """
                CREATE TRIGGER clips_cjk_ad AFTER DELETE ON clips
                BEGIN
                    DELETE FROM clips_cjk_fts WHERE rowid = OLD.id;
                END;
                """)

            // 兼容旧库升级：为已有 clips 分批回填 CJK 二元索引
            let insertStmt = try db.makeStatement(
                sql: "INSERT INTO clips_cjk_fts(rowid, cjk_tokens) VALUES (?, ?)"
            )
            let rows = try Row.fetchCursor(
                db,
                sql: "SELECT id, text_content FROM clips WHERE text_content IS NOT NULL"
            )
            while let row = try rows.next() {
                guard let id: Int64 = row["id"],
                      let text: String = row["text_content"] else { continue }
                let tokens = CJKTokenizer.bigramDocument(from: text)
                if !tokens.isEmpty {
                    try insertStmt.execute(arguments: [id, tokens])
                }
            }
        }
    }

    /// v3：一次性扩展底座——为 clips 增加别名/OCR/专属热键列、升级 3 列 External Content FTS5、
    /// 并创建 tags / clip_tags / snippets 表，避免后续版本反复重建百万级 FTS5 索引
    private static func registerV3(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v3_ocr_metadata_tags_snippets") { db in
            // 1. 扩展 clips 主表列
            try db.execute(sql: "ALTER TABLE clips ADD COLUMN title TEXT;")
            try db.execute(sql: "ALTER TABLE clips ADD COLUMN ocr_text TEXT;")
            try db.execute(sql: "ALTER TABLE clips ADD COLUMN ocr_status INTEGER NOT NULL DEFAULT 0;")
            try db.execute(sql: "ALTER TABLE clips ADD COLUMN pin_shortcut TEXT;")

            // 置顶单键热键部分唯一索引（仅非空值约束唯一）
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_clips_pin_shortcut
                    ON clips (pin_shortcut)
                    WHERE pin_shortcut IS NOT NULL;
                """)

            // 加速后台 OCR 队列拉取待识别图片（部分索引，百万条下零扫描开销）
            try db.execute(sql: """
                CREATE INDEX idx_clips_pending_ocr
                    ON clips (id DESC)
                    WHERE type = 'image' AND ocr_status = 0;
                """)

            // 2. 升级 clips_fts 为 3 列 External Content FTS5（title / text_content / ocr_text）
            try db.execute(sql: "DROP TRIGGER IF EXISTS clips_ai;")
            try db.execute(sql: "DROP TRIGGER IF EXISTS clips_ad;")
            try db.execute(sql: "DROP TRIGGER IF EXISTS clips_au;")
            try db.execute(sql: "DROP TABLE IF EXISTS clips_fts;")

            try db.execute(sql: """
                CREATE VIRTUAL TABLE clips_fts USING fts5(
                    title,
                    text_content,
                    ocr_text,
                    content='clips',
                    content_rowid='id',
                    tokenize='trigram case_sensitive 0'
                );
                """)

            // 从现有 clips 表原子重建 FTS5 倒排索引
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES('rebuild');")

            // 重新创建 3 列同步触发器（限定 OF title, text_content, ocr_text，避免高频更新 last_used_at 触发重写）
            try db.execute(sql: """
                CREATE TRIGGER clips_ai AFTER INSERT ON clips
                BEGIN
                    INSERT INTO clips_fts(rowid, title, text_content, ocr_text)
                    VALUES (NEW.id, NEW.title, NEW.text_content, NEW.ocr_text);
                END;
                """)

            try db.execute(sql: """
                CREATE TRIGGER clips_ad AFTER DELETE ON clips
                BEGIN
                    INSERT INTO clips_fts(clips_fts, rowid, title, text_content, ocr_text)
                    VALUES ('delete', OLD.id, OLD.title, OLD.text_content, OLD.ocr_text);
                END;
                """)

            try db.execute(sql: """
                CREATE TRIGGER clips_au AFTER UPDATE OF title, text_content, ocr_text ON clips
                BEGIN
                    INSERT INTO clips_fts(clips_fts, rowid, title, text_content, ocr_text)
                    VALUES ('delete', OLD.id, OLD.title, OLD.text_content, OLD.ocr_text);
                    INSERT INTO clips_fts(rowid, title, text_content, ocr_text)
                    VALUES (NEW.id, NEW.title, NEW.text_content, NEW.ocr_text);
                END;
                """)

            // 3. 创建分组/标签多对多表（供 v0.3.0 使用）
            try db.execute(sql: """
                CREATE TABLE tags (
                    id         INTEGER PRIMARY KEY AUTOINCREMENT,
                    name       TEXT NOT NULL UNIQUE,
                    color      TEXT NOT NULL DEFAULT '#3B82F6',
                    icon       TEXT,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                );
                """)

            try db.execute(sql: """
                CREATE TABLE clip_tags (
                    tag_id  INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                    clip_id INTEGER NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                    PRIMARY KEY (tag_id, clip_id)
                );
                """)

            try db.execute(sql: """
                CREATE INDEX idx_clip_tags_clip ON clip_tags (clip_id, tag_id);
                """)

            // 4. 创建独立常驻文本片段表（供 v0.4.0 使用，完全独立于历史清理策略）
            try db.execute(sql: """
                CREATE TABLE snippets (
                    id         INTEGER PRIMARY KEY AUTOINCREMENT,
                    title      TEXT NOT NULL,
                    content    TEXT NOT NULL,
                    keyword    TEXT UNIQUE,
                    folder     TEXT NOT NULL DEFAULT '默认',
                    shortcut   TEXT,
                    use_count  INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                """)
        }
    }
}
