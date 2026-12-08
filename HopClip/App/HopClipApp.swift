// HopClipApp.swift
// HopClip 菜单栏应用入口（接入 MacAppShell：防双开、GitHub Releases 更新、关于窗口、开机自启与诊断反馈）

import AppKit
import HopClipCore
import MacAppShell
import MacAppShellCore
import SwiftUI

@main
struct HopClipApp: App {
    @NSApplicationDelegateAdaptor(HopClipAppDelegate.self) private var appDelegate

    var body: some Scene {
        // 使用原生 AppKit StatusBarController 托管菜单栏，避免 macOS 26 下 SwiftUI MenuBarExtra 触发 terminationOnRemoval
        Settings {
            EmptyView()
        }
    }
}

/// 负责在应用启动最早期执行防双开检测、静默开机判定、菜单栏创建以及唤醒监听
@MainActor
final class HopClipAppDelegate: NSObject, NSApplicationDelegate {
    private let singleInstanceGuard = SingleInstanceGuard()
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let allowMultiple: Bool
        #if DEBUG
        allowMultiple = CommandLine.arguments.contains("--allow-multiple")
        #else
        allowMultiple = false
        #endif

        // 1. 防双开：若已有实例运行，通知旧实例唤起后立即退出，避免重复打开数据库与冲突快捷键
        if !allowMultiple, singleInstanceGuard.terminateIfDuplicate() {
            return
        }

        // 2. 检测是否为开机自启静默拉起（若是则跳过首次权限引导弹窗，避免打断登录流程）
        let launchedAsLoginItem = LaunchAtLoginController.isLaunchedAsLoginItem()

        // 3. 初始化应用核心运行时与 MacAppShell 更新/关于模块
        let runtime = AppRuntimeState.shared
        runtime.bootstrap(
            launchedAsLoginItem: launchedAsLoginItem,
            singleInstanceGuard: singleInstanceGuard
        )

        // 4. 创建原生状态栏图标与菜单
        self.statusBarController = StatusBarController(appState: runtime)

        // 5. 监听后续重复启动发来的唤醒请求（菜单栏应用直接唤出历史面板）
        singleInstanceGuard.observeActivationRequests { [weak runtime] in
            runtime?.showPanel()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusBarController?.invalidate()
        statusBarController = nil
        singleInstanceGuard.stopObserving()
        AppRuntimeState.shared.stop()
    }
}

/// 负责应用启动时组装核心层、历史面板、权限引导窗、设置窗口以及 MacAppShell 基础设施
@MainActor
final class AppRuntimeState: ObservableObject {
    static let shared = AppRuntimeState()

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
    private(set) var ocrSettingsStore: OCRSettingsStore?
    private(set) var ocrWorker: OCRWorker?
    private(set) var clipboardMonitor: ClipboardMonitor?
    private(set) var pasteService: PasteService?
    private(set) var panelController: PanelController?

    let launchAtLoginController = LaunchAtLoginController()
    let updater = GitHubUpdateChecker(metadata: AppShellConfig.metadata)

    private let accessibilityChecker = AccessibilityChecker()
    private var accessibilityGuideController: AccessibilityGuideWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var aboutWindowController: AboutWindowController?
    private var retentionTimer: Timer?
    private var dataDirectoryURL: URL?
    private var lastKnownClipCount: Int?
    private var isBootstrapped = false

    private init() {
        self.isAccessibilityTrusted = accessibilityChecker.isTrusted
    }

    func bootstrap(
        launchedAsLoginItem: Bool,
        singleInstanceGuard: SingleInstanceGuard
    ) {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        // 关键联动：在线更新重启前停止防双开监听并有序收尾，防止新版本被误拦截
        updater.onBeforeTerminate = { [weak self, weak singleInstanceGuard] in
            singleInstanceGuard?.stopObserving()
            self?.stop()
        }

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
            let ocrSettings = OCRSettingsStore()

            let ocrWorker = OCRWorker(
                storage: storage,
                ocrService: VisionOCRService(),
                settingsStore: ocrSettings,
                onOCRCompleted: { [weak self] updatedItem in
                    Task { @MainActor [weak self] in
                        self?.panelController?.viewModel.handleOCRCompleted(updatedItem)
                    }
                }
            )

            let monitor = ClipboardMonitor(
                storage: storage,
                pasteboard: SystemPasteboardReader(),
                appProvider: SystemFrontmostApplicationProvider(),
                ignoredApps: ignoredApps,
                onSaved: { [weak self] saveResult in
                    Task { @MainActor [weak self] in
                        self?.refreshClipCountSnapshot()
                    }
                    if saveResult.item.type == .image && saveResult.item.ocrStatus == .pending {
                        Task {
                            await ocrWorker.enqueue(clipID: saveResult.item.id)
                        }
                    }
                },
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
            viewModel.onCopyPlainTextOnly = { [weak monitor] text in
                let writeBlock = {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                }
                if let monitor {
                    monitor.performSelfWrite(writeBlock)
                } else {
                    writeBlock()
                }
            }
            let controller = PanelController(viewModel: viewModel)

            self.dataDirectoryURL = paths.rootDirectoryURL
            self.databaseManager = dbManager
            self.clipStorage = storage
            self.searchService = search
            self.ignoredAppsStore = ignoredApps
            self.retentionPolicyStore = retentionStore
            self.ocrSettingsStore = ocrSettings
            self.ocrWorker = ocrWorker
            self.clipboardMonitor = monitor
            self.pasteService = paste
            self.panelController = controller

            monitor.start()
            Task {
                await ocrWorker.start()
            }
            refreshClipCountSnapshot()
            scheduleRetentionCleanup()
            updater.startScheduledChecks()

            if !launchedAsLoginItem {
                checkAccessibilityOnFirstLaunch()
            }
        } catch {
            self.initializationError = error.localizedDescription
        }
    }

    // MARK: - 面板、设置、关于、更新与反馈入口

    func showPanel() {
        refreshAccessibilityStatus()
        panelController?.show()
    }

    func showSettings() {
        guard let storage = clipStorage,
              let ignoredApps = ignoredAppsStore,
              let retentionStore = retentionPolicyStore,
              let ocrSettings = ocrSettingsStore,
              let dataDir = dataDirectoryURL else {
            return
        }

        if settingsWindowController == nil {
            let worker = self.ocrWorker
            let vm = SettingsViewModel(
                storage: storage,
                ignoredAppsStore: ignoredApps,
                retentionPolicyStore: retentionStore,
                ocrSettingsStore: ocrSettings,
                accessibilityChecker: accessibilityChecker,
                launchAtLoginController: launchAtLoginController,
                updater: updater,
                dataDirectoryURL: dataDir,
                extraDiagnostics: { [weak self] in
                    self?.makeDiagnosticFields() ?? []
                },
                onAccessibilityTrustChanged: { [weak self] trusted in
                    self?.isAccessibilityTrusted = trusted
                },
                onOCREnabledChanged: { enabled in
                    if enabled {
                        Task { await worker?.triggerBackfill() }
                    }
                },
                onPositionModeChanged: { [weak self] mode in
                    self?.panelController?.viewModel.positionMode = mode
                },
                onAppearanceModeChanged: { [weak self] mode in
                    self?.panelController?.viewModel.onAppearanceModeChanged?(mode)
                },
                onTagsChanged: { [weak self] in
                    self?.panelController?.viewModel.refreshTagsListAsync()
                }
            )
            settingsWindowController = SettingsWindowController(viewModel: vm)
        }
        settingsWindowController?.show()
    }

    func showAboutWindow() {
        if aboutWindowController == nil {
            aboutWindowController = AboutWindowController(
                metadata: AppShellConfig.metadata,
                extraDiagnostics: { [weak self] in
                    self?.makeDiagnosticFields() ?? []
                },
                onCheckForUpdates: { [weak self] in
                    self?.checkForUpdates()
                }
            )
        }
        aboutWindowController?.showWindow()
    }

    func checkForUpdates() {
        Task {
            await updater.check(userInitiated: true, presentAlert: true)
        }
    }

    func openFeedbackIssue() {
        DiagnosticsReporter.openGitHubIssue(
            metadata: AppShellConfig.metadata,
            extraFields: makeDiagnosticFields()
        )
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
        updater.stopScheduledChecks()
        retentionTimer?.invalidate()
        retentionTimer = nil
        if let worker = ocrWorker {
            Task { await worker.stop() }
        }
        settingsWindowController?.close()
        accessibilityGuideController?.close()
        panelController?.hide()
        clipboardMonitor?.stop()
    }

    // MARK: - 诊断信息（严格脱敏，不包含任何剪贴板历史内容或敏感路径）

    func makeDiagnosticFields() -> [DiagnosticsField] {
        var fields: [DiagnosticsField] = [
            DiagnosticsField(
                label: "Accessibility",
                value: accessibilityChecker.isTrusted ? "Granted" : "Not Granted"
            ),
            DiagnosticsField(
                label: "Clipboard Monitor",
                value: isPaused ? "Paused" : "Active"
            ),
            DiagnosticsField(
                label: "Ignored Apps Count",
                value: "\(ignoredAppsStore?.bundleIDs.count ?? 0)"
            )
        ]

        if let policy = retentionPolicyStore?.policy {
            let policyDesc: String
            if !policy.isEnabled {
                policyDesc = "Disabled (Permanent)"
            } else {
                var parts: [String] = []
                if let days = policy.maxAgeDays { parts.append("maxAge=\(days)d") }
                if let maxCount = policy.maxItemCount { parts.append("maxItems=\(maxCount)") }
                policyDesc = parts.joined(separator: ", ")
            }
            fields.append(DiagnosticsField(label: "Retention Policy", value: policyDesc))
        }

        if let count = lastKnownClipCount {
            fields.append(DiagnosticsField(label: "Stored Clips", value: "\(count)"))
        }

        return fields
    }

    // MARK: - 内部维护任务

    private func refreshClipCountSnapshot() {
        guard let storage = clipStorage else { return }
        Task { [weak self] in
            if let count = try? await storage.totalCount() {
                self?.lastKnownClipCount = count
            }
        }
    }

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
enum MenuBarIconFactory {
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
