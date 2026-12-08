// HopClipApp.swift
// HopClip 菜单栏应用入口（阶段 2：接入剪贴板监听与菜单栏暂停/恢复开关）

import AppKit
import SwiftUI
import HopClipCore

@main
struct HopClipApp: App {
    @StateObject private var appState = AppRuntimeState()

    var body: some Scene {
        MenuBarExtra {
            if let errorMessage = appState.initializationError {
                Text("存储初始化失败：\(errorMessage)")
                    .foregroundStyle(.secondary)
            } else {
                Text(appState.isPaused ? "HopClip（已暂停记录）" : "HopClip（正在监听剪贴板）")
                    .font(.headline)

                if let lastError = appState.lastMonitorError {
                    Text("最近错误：\(lastError)")
                        .foregroundStyle(.secondary)
                }

                Divider()

                Button(appState.isPaused ? "恢复记录" : "暂停记录") {
                    appState.togglePause()
                }
            }

            Divider()

            Button("退出 HopClip") {
                appState.stop()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            if appState.isPaused {
                Image(nsImage: MenuBarIconFactory.pausedClipboardIcon)
                    .accessibilityLabel("HopClip（已暂停）")
            } else {
                Image(systemName: "doc.on.clipboard")
                    .accessibilityLabel("HopClip")
            }
        }
    }
}

/// 负责应用启动时组装 Storage 与 ClipboardMonitor，并管理菜单栏暂停状态
@MainActor
final class AppRuntimeState: ObservableObject {
    @Published private(set) var initializationError: String?
    @Published private(set) var lastMonitorError: String?
    @Published private(set) var isPaused: Bool = false

    private(set) var databaseManager: DatabaseManager?
    private(set) var clipStorage: SQLiteClipStorage?
    private(set) var ignoredAppsStore: IgnoredAppsStore?
    private(set) var clipboardMonitor: ClipboardMonitor?

    init() {
        do {
            let paths = try StoragePaths.defaultPaths()
            let dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
            let blobStore = try BlobStore(
                blobsDirectoryURL: paths.blobsDirectoryURL,
                thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
            )
            let storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)
            let ignoredApps = IgnoredAppsStore()

            let monitor = ClipboardMonitor(
                storage: storage,
                pasteboard: SystemPasteboardReader(),
                appProvider: SystemFrontmostApplicationProvider(),
                ignoredApps: ignoredApps,
                onError: { [weak self] error in
                    Task { @MainActor [weak self] in
                        self?.lastMonitorError = error.localizedDescription
                    }
                }
            )

            self.databaseManager = dbManager
            self.clipStorage = storage
            self.ignoredAppsStore = ignoredApps
            self.clipboardMonitor = monitor

            monitor.start()
        } catch {
            self.initializationError = error.localizedDescription
        }
    }

    func togglePause() {
        guard let monitor = clipboardMonitor else { return }
        let nextPaused = !isPaused
        monitor.setPaused(nextPaused)
        isPaused = nextPaused
    }

    func stop() {
        clipboardMonitor?.stop()
    }
}

/// 生成菜单栏暂停态使用的带斜线模板图标（SF Symbols 未内置 doc.on.clipboard.slash）
private enum MenuBarIconFactory {
    static let pausedClipboardIcon: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
            if let baseSymbol = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let symbolSize = baseSymbol.size
                let drawRect = NSRect(
                    x: (rect.width - symbolSize.width) / 2,
                    y: (rect.height - symbolSize.height) / 2,
                    width: symbolSize.width,
                    height: symbolSize.height
                )
                baseSymbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 0.65)
            }

            // 绘制从左上到右下的斜线（先用 clear 描边留白，再画实线，与原生 SF Symbol 斜线风格一致）
            let start = NSPoint(x: 3.0, y: 15.0)
            let end = NSPoint(x: 15.0, y: 3.0)

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .clear
            let cutout = NSBezierPath()
            cutout.lineWidth = 3.2
            cutout.lineCapStyle = .round
            cutout.move(to: start)
            cutout.line(to: end)
            cutout.stroke()
            NSGraphicsContext.restoreGraphicsState()

            NSColor.black.setStroke()
            let slash = NSBezierPath()
            slash.lineWidth = 1.5
            slash.lineCapStyle = .round
            slash.move(to: start)
            slash.line(to: end)
            slash.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }()
}
