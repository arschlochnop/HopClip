// HopClipApp.swift
// HopClip 菜单栏应用入口（阶段 6：完整菜单栏菜单、标准设置窗口与可选清理策略调度）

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
                Button("打开剪贴板历史") {
                    DispatchQueue.main.async {
                        appState.showPanel()
                    }
                }

                Divider()

                Button(appState.isPaused ? "恢复记录" : "暂停记录") {
                    appState.togglePause()
                }

                if !appState.isAccessibilityTrusted {
                    Button("授予辅助功能权限…") {
                        DispatchQueue.main.async {
                            appState.showAccessibilityGuide()
                        }
                    }
                }

                Button("设置…") {
                    DispatchQueue.main.async {
                        appState.showSettings()
                    }
                }
                .keyboardShortcut(",")

                if let lastError = appState.lastMonitorError {
                    Text("最近错误：\(lastError)")
                        .foregroundStyle(.secondary)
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

/// 负责应用启动时组装核心层、历史面板、权限引导窗、设置窗口与可选清理定时任务
@MainActor
final class AppRuntimeState: ObservableObject {
    private static let hasShownAccessibilityGuideKey = "com.hopclip.hasShownAccessibilityGuide"

    @Published private(set) var initializationError: String?
    @Published private(set) var lastMonitorError: String?
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var isAccessibilityTrusted: Bool = false

    private(set) var databaseManager: DatabaseManager?
    private(set) var clipStorage: SQLiteClipStorage?
    private(set) var searchService: SQLiteSearchService?
    private(set) var ignoredAppsStore: IgnoredAppsStore?
    private(set) var retentionPolicyStore: RetentionPolicyStore?
    private(set) var clipboardMonitor: ClipboardMonitor?
    private(set) var pasteService: PasteService?
    private(set) var panelController: PanelController?

    private let accessibilityChecker = AccessibilityChecker()
    private var accessibilityGuideController: AccessibilityGuideWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var retentionTimer: Timer?
    private var dataDirectoryURL: URL?

    init() {
        self.isAccessibilityTrusted = accessibilityChecker.isTrusted

        do {
            let paths = try StoragePaths.defaultPaths()
            let dbManager = try DatabaseManager(databaseURL: paths.databaseURL)
            let blobStore = try BlobStore(
                blobsDirectoryURL: paths.blobsDirectoryURL,
                thumbnailsDirectoryURL: paths.thumbnailsDirectoryURL
            )
            let storage = SQLiteClipStorage(databaseManager: dbManager, blobStore: blobStore)
            let search = SQLiteSearchService(databaseManager: dbManager)
            let ignoredApps = IgnoredAppsStore()
            let retentionStore = RetentionPolicyStore()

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

            let writer = ClipboardWriter(storage: storage, monitor: monitor)
            let paste = PasteService(
                clipboardWriter: writer,
                accessibilityChecker: accessibilityChecker,
                keySynthesizer: CGEventKeySynthesizer()
            )
            let thumbnailCache = ThumbnailImageCache(blobStore: blobStore)
            let viewModel = PanelViewModel(
                storage: storage,
                searchService: search,
                pasteService: paste,
                thumbnailCache: thumbnailCache
            )
            let controller = PanelController(viewModel: viewModel)

            self.dataDirectoryURL = paths.rootDirectoryURL
            self.databaseManager = dbManager
            self.clipStorage = storage
            self.searchService = search
            self.ignoredAppsStore = ignoredApps
            self.retentionPolicyStore = retentionStore
            self.clipboardMonitor = monitor
            self.pasteService = paste
            self.panelController = controller

            monitor.start()
            scheduleRetentionCleanup()
            checkAccessibilityOnFirstLaunch()
        } catch {
            self.initializationError = error.localizedDescription
        }
    }

    func showPanel() {
        refreshAccessibilityStatus()
        panelController?.show()
    }

    func showSettings() {
        guard let storage = clipStorage,
              let ignoredApps = ignoredAppsStore,
              let retentionStore = retentionPolicyStore,
              let dataDir = dataDirectoryURL else {
            return
        }

        if settingsWindowController == nil {
            let vm = SettingsViewModel(
                storage: storage,
                ignoredAppsStore: ignoredApps,
                retentionPolicyStore: retentionStore,
                accessibilityChecker: accessibilityChecker,
                dataDirectoryURL: dataDir,
                onAccessibilityTrustChanged: { [weak self] trusted in
                    self?.isAccessibilityTrusted = trusted
                }
            )
            settingsWindowController = SettingsWindowController(viewModel: vm)
        }
        settingsWindowController?.show()
    }

    func showAccessibilityGuide() {
        if accessibilityGuideController == nil {
            accessibilityGuideController = AccessibilityGuideWindowController(
                accessibilityChecker: accessibilityChecker,
                onTrustChanged: { [weak self] trusted in
                    self?.isAccessibilityTrusted = trusted
                }
            )
        }
        accessibilityGuideController?.show()
    }

    func refreshAccessibilityStatus() {
        isAccessibilityTrusted = accessibilityChecker.isTrusted
    }

    func togglePause() {
        guard let monitor = clipboardMonitor else { return }
        let nextPaused = !isPaused
        monitor.setPaused(nextPaused)
        isPaused = nextPaused
    }

    func stop() {
        retentionTimer?.invalidate()
        retentionTimer = nil
        settingsWindowController?.close()
        accessibilityGuideController?.close()
        panelController?.hide()
        clipboardMonitor?.stop()
    }

    /// 启动时与每小时在后台按需执行一次可选清理策略（默认关闭时直接空转返回）
    private func scheduleRetentionCleanup() {
        runRetentionCleanupIfEnabled()

        let timer = Timer(timeInterval: 3_600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runRetentionCleanupIfEnabled()
            }
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        self.retentionTimer = timer
    }

    private func runRetentionCleanupIfEnabled() {
        guard let storage = clipStorage,
              let policy = retentionPolicyStore?.policy,
              policy.isEnabled else {
            return
        }
        Task.detached(priority: .utility) {
            _ = try? await storage.applyRetentionPolicy(policy)
        }
    }

    private func checkAccessibilityOnFirstLaunch() {
        let trusted = accessibilityChecker.isTrusted
        isAccessibilityTrusted = trusted
        guard !trusted else { return }

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.hasShownAccessibilityGuideKey) {
            defaults.set(true, forKey: Self.hasShownAccessibilityGuideKey)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.accessibilityChecker.isTrusted else { return }
                self.showAccessibilityGuide()
            }
        }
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
