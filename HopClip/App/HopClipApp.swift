// HopClipApp.swift
// HopClip 菜单栏应用骨架入口（阶段 1）

import SwiftUI
import HopClipCore

@main
struct HopClipApp: App {
    /// 存储层管理器（阶段 1 仅完成数据库初始化，不做监听与面板 UI）
    @StateObject private var bootstrapper = AppBootstrapper()

    var body: some Scene {
        MenuBarExtra {
            Text("HopClip")
                .font(.headline)

            if let errorMessage = bootstrapper.initializationError {
                Text("存储初始化失败：\(errorMessage)")
                    .foregroundStyle(.secondary)
            } else {
                Text("存储层已就绪")
                    .foregroundStyle(.secondary)
            }

            Divider()

            Button("退出 HopClip") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            Image(systemName: "doc.on.clipboard")
                .accessibilityLabel("HopClip")
        }
    }
}

/// 负责在应用启动时初始化本地存储目录与 SQLite 数据库
@MainActor
final class AppBootstrapper: ObservableObject {
    @Published private(set) var initializationError: String?
    private(set) var databaseManager: DatabaseManager?
    private(set) var clipStorage: SQLiteClipStorage?

    init() {
        do {
            let paths = try StoragePaths.defaultPaths()
            let dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
            let blobStore = try BlobStore(
                blobsDirectoryURL: paths.blobsDirectoryURL,
                thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
            )
            self.databaseManager = dbManager
            self.clipStorage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)
        } catch {
            self.initializationError = error.localizedDescription
        }
    }
}
