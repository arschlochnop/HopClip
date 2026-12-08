// ClipboardMonitor.swift
// 剪贴板监听器：0.5s 轮询 changeCount、隐私过滤、忽略应用、暂停开关、防自身重复写入、后台串行入库

import Foundation

/// 剪贴板轮询监听器的默认实现
@MainActor
public final class ClipboardMonitor: ClipboardMonitorProtocol {
    /// 默认轮询间隔（0.5 秒，按 SPEC 3.1）
    public nonisolated static let defaultPollInterval: TimeInterval = 0.5

    private let storage: any ClipStorageProtocol
    private let pasteboard: any PasteboardReading
    private let appProvider: any FrontmostApplicationProviding
    private let ignoredApps: any IgnoredAppsProviding
    private let pollInterval: TimeInterval
    private let nowProvider: @Sendable () -> TimeInterval
    private let onError: (@Sendable (Error) -> Void)?
    private let onSaved: (@Sendable (SaveClipResult) -> Void)?

    private var timer: Timer?
    private var lastObservedChangeCount: Int
    private var ignoredChangeCounts: Set<Int> = []
    /// 后台串行入库队列（保证快速连续复制严格按时间先后落盘，同时不阻塞主线程）
    private var pendingSaveTask: Task<Void, Never>?

    public private(set) var isMonitoring: Bool = false
    public private(set) var isPaused: Bool = false

    public init(
        storage: any ClipStorageProtocol,
        pasteboard: (any PasteboardReading)? = nil,
        appProvider: (any FrontmostApplicationProviding)? = nil,
        ignoredApps: any IgnoredAppsProviding = IgnoredAppsStore(),
        pollInterval: TimeInterval = ClipboardMonitor.defaultPollInterval,
        nowProvider: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
        onSaved: (@Sendable (SaveClipResult) -> Void)? = nil,
        onError: (@Sendable (Error) -> Void)? = nil
    ) {
        let resolvedPasteboard = pasteboard ?? SystemPasteboardReader()
        let resolvedAppProvider = appProvider ?? SystemFrontmostApplicationProvider()
        self.storage = storage
        self.pasteboard = resolvedPasteboard
        self.appProvider = resolvedAppProvider
        self.ignoredApps = ignoredApps
        self.pollInterval = max(0.05, pollInterval)
        self.nowProvider = nowProvider
        self.onSaved = onSaved
        self.onError = onError
        // 初始化时同步当前 changeCount，不把启动前遗留的系统剪贴板当作新复制事件
        self.lastObservedChangeCount = resolvedPasteboard.changeCount
    }

    deinit {
        timer?.invalidate()
    }

    public func start() {
        guard !isMonitoring else { return }
        lastObservedChangeCount = pasteboard.changeCount
        isMonitoring = true

        let interval = pollInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollIfChanged()
            }
        }
        // 允许少量调度容差以降低常驻能耗
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        isMonitoring = false
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        // 无论暂停还是恢复，都同步当前 changeCount，确保恢复后不会补录暂停期间复制的内容
        lastObservedChangeCount = pasteboard.changeCount
    }

    public func ignoreChangeCount(_ changeCount: Int) {
        ignoredChangeCounts.insert(changeCount)
        if changeCount > lastObservedChangeCount {
            lastObservedChangeCount = changeCount
        }
    }

    public func performSelfWrite(_ writeBlock: () throws -> Void) rethrows {
        try writeBlock()
        let updatedCount = pasteboard.changeCount
        ignoredChangeCounts.insert(updatedCount)
        lastObservedChangeCount = updatedCount
    }

    /// 立即检查一次剪贴板变化并触发后台保存（供定时器及单元测试调用）
    @discardableResult
    public func pollIfChanged() -> Bool {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastObservedChangeCount else {
            return false
        }
        lastObservedChangeCount = currentCount

        // 1. 暂停状态下跳过记录（lastObservedChangeCount 已推进，恢复后不会补录）
        if isPaused {
            return false
        }

        // 2. 应用自身写入剪贴板（如粘贴历史条目）跳过重复记录
        if ignoredChangeCounts.remove(currentCount) != nil {
            return false
        }
        // 清理过旧的忽略计数防止集合增长
        if !ignoredChangeCounts.isEmpty {
            ignoredChangeCounts = ignoredChangeCounts.filter { $0 > currentCount }
        }

        // 3. 优先检查隐私标记（在读取任何剪贴板内容字节之前完成，避免触发密码管理器延迟提供者）
        let types = pasteboard.types
        if PasteboardExtractor.containsPrivacyMarker(types: types) {
            return false
        }

        // 4. 检查前台来源应用是否处于忽略列表
        let frontmostApp = appProvider.frontmostApplication()
        if ignoredApps.isIgnored(bundleID: frontmostApp?.bundleID) {
            return false
        }

        // 5. 快速抓取剪贴板快照
        guard let snapshot = PasteboardExtractor.captureSnapshot(from: pasteboard) else {
            return false
        }

        let timestamp = nowProvider()
        enqueueBackgroundSave(
            snapshot: snapshot,
            frontmostApp: frontmostApp,
            timestamp: timestamp
        )
        return true
    }

    /// 等待所有已入队的后台保存任务完成（主要用于单元测试与优雅退出）
    public func waitForPendingSaves() async {
        await pendingSaveTask?.value
    }

    // MARK: - 后台串行入库

    private func enqueueBackgroundSave(
        snapshot: PasteboardRawSnapshot,
        frontmostApp: FrontmostAppInfo?,
        timestamp: TimeInterval
    ) {
        let previousTask = pendingSaveTask
        let storage = self.storage
        let onSaved = self.onSaved
        let onError = self.onError

        // 使用 detached task 在非主线程完成 TIFF->PNG 归一化、SHA-256 与数据库写入，并通过串联 previousTask 保证顺序
        let nextTask = Task.detached(priority: .userInitiated) {
            await previousTask?.value

            guard let payload = PasteboardExtractor.buildPayload(from: snapshot) else {
                return
            }

            let draft = ClipDraft(
                payload: payload,
                sourceBundleID: frontmostApp?.bundleID,
                sourceAppName: frontmostApp?.appName,
                timestamp: timestamp
            )

            do {
                let result = try await storage.save(draft)
                onSaved?(result)
            } catch {
                onError?(error)
            }
        }
        pendingSaveTask = nextTask
    }
}
