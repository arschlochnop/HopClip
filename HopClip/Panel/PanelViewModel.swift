// PanelViewModel.swift
// 历史面板状态管理：80ms 防抖、SearchService 全量搜索 + 可视化筛选联动 + Keyset 分页、
// 独立 PreviewStore 避免列表重绘、预览 LRU 缓存、后台图像下采样与离线 OCR 实时刷新

import AppKit
import Foundation
import HopClipCore
import ImageIO

/// 预览区展示的单条文件路径及其磁盘存在状态
struct PreviewFileEntry: Identifiable, Equatable, Sendable {
    let id: String
    let path: String
    let fileName: String
    let exists: Bool

    init(path: String, exists: Bool) {
        self.id = path
        self.path = path
        self.fileName = URL(fileURLWithPath: path).lastPathComponent
        self.exists = exists
    }
}

/// 预览区聚合状态（一次性原子赋值，避免多次 objectWillChange 触发重绘）
struct PreviewSnapshot {
    let detail: ClipItem
    /// 后台预构建的 NSAttributedString，直接交给原生 NSTextView（allowsNonContiguousLayout）实现 3ms 视口懒排版
    let nsAttributedText: NSAttributedString?
    let attributedOCRText: AttributedString?
    let isTextTruncated: Bool
    let image: NSImage?
    let fileEntries: [PreviewFileEntry]
}

/// 面板内轻量浮层弹窗（标签选择器 / 别名与热键编辑），避免 SwiftUI popover 在 non-activating NSPanel 下抢焦点或误关闭
enum PanelOverlay: Equatable {
    case tagPicker(clipID: Int64)
    case aliasEditor(clipID: Int64)
}

/// 预览区就地编辑模式
enum InlineEditMode: Equatable {
    case text(clipID: Int64, wasRichText: Bool)
    case ocr(clipID: Int64)

    var clipID: Int64 {
        switch self {
        case .text(let id, _), .ocr(let id):
            return id
        }
    }
}

/// 独立预览状态容器：只驱动 PreviewPaneView，加载完成时绝不触发左侧 ClipListView 与顶部搜索/筛选栏重绘
@MainActor
final class PreviewStore: ObservableObject {
    @Published private(set) var snapshot: PreviewSnapshot?
    @Published private(set) var isLoading: Bool = false

    func setLoading(_ loading: Bool) {
        if isLoading != loading {
            isLoading = loading
        }
    }

    func update(snapshot: PreviewSnapshot?) {
        self.snapshot = snapshot
        self.isLoading = false
    }

    func clear() {
        self.snapshot = nil
        self.isLoading = false
    }
}

/// 历史面板的核心视图模型
@MainActor
final class PanelViewModel: ObservableObject {
    /// 每页分页大小（SPEC 3.3：每页 50 条）
    static let pageSize: Int = 50
    /// 搜索输入防抖间隔（SPEC 3.3：80ms）
    static let searchDebounceNanoseconds: UInt64 = 80_000_000
    /// 右侧预览区文本最大渲染字符数（SPEC 4.5：前 2 万字符）
    static let maxPreviewCharacters: Int = 20_000
    /// 右侧预览图片下采样最大边长（覆盖 2x Retina 预览区，防止 4K/5K 原图主线程卡顿）
    static let maxPreviewImagePixelSize: Int = 1_200
    /// 计数展示阈值（SPEC 3.4：超过 10,000 显示 "10,000+"）
    static let countDisplayCap: Int = 10_000

    // MARK: - 依赖

    private let storage: any ClipStorageProtocol
    private let searchService: any SearchServiceProtocol
    private let pasteService: any PasteServiceProtocol
    let thumbnailCache: ThumbnailImageCache
    /// 独立预览状态，避免右侧预览刷新波及左侧列表
    let previewStore = PreviewStore()

    var onDismissRequested: (() -> Void)?
    /// 粘贴前准备回调（非固定态关闭面板归还焦点；固定态保持可见并归还焦点给前台应用）
    var onDismissAndAwaitHidden: (() async -> Void)?
    /// 无辅助功能权限降级为“仅复制到剪贴板”时的提示回调
    var onPasteFallbackWithoutPermission: (() -> Void)?
    /// 通用轻量反馈提示回调
    var onToastMessage: ((String) -> Void)?
    /// 固定窗口状态变更回调（同步 FloatingPanel 拖拽能力）
    var onWindowPinChanged: ((Bool) -> Void)?
    /// 定位模式变更回调（面板打开时立即调整位置）
    var onPositionModeChanged: ((PanelPositionMode) -> Void)?
    /// 外观模式变更回调（立即切换深色/浅色/跟随系统毛玻璃）
    var onAppearanceModeChanged: ((PanelAppearanceMode) -> Void)?
    /// 将纯文本（如图片 OCR 识别文字）安全写入系统剪贴板（不触发自身重复监听）
    var onCopyPlainTextOnly: ((String) -> Void)?

    // MARK: - 发布状态（搜索、可视化筛选、窗口控制）

    @Published var searchText: String = "" {
        didSet {
            guard oldValue != searchText else { return }
            scheduleSearchDebounced()
        }
    }

    /// 界面可视化筛选状态（与搜索框手打语法自动合并）
    @Published var selectedTypeFilter: ClipTypeFilter?
    @Published var pinnedFilterOnly: Bool = false
    @Published var selectedTimePreset: TimeRangePreset?
    @Published var selectedAppSource: AppSource?
    @Published var selectedTagFilter: ClipTag?
    @Published private(set) var availableAppSources: [AppSource] = []
    @Published private(set) var availableTags: [ClipTag] = []
    /// 当前已加载列表页每个条目对应的标签集合（单条批量查询，避免 N+1）
    @Published private(set) var tagsByClipID: [Int64: [ClipTag]] = [:]

    /// 弹窗定位模式与固定窗口状态
    @Published var positionMode: PanelPositionMode = PanelPositionStore.shared.mode
    @Published var isWindowPinned: Bool = false

    /// 面板内浮层弹窗与就地编辑态（v0.3.0）
    @Published var activeOverlay: PanelOverlay?
    @Published private(set) var inlineEditMode: InlineEditMode?
    @Published var inlineEditDraft: String = ""

    var isEditingInline: Bool { inlineEditMode != nil }
    var isInputCapturedBySubEditor: Bool { inlineEditMode != nil || activeOverlay != nil }

    @Published private(set) var activeQuery: SearchQuery = SearchQuery(rawText: "")
    @Published private(set) var items: [ClipListItem] = []
    @Published private(set) var selectedID: Int64?
    /// 仅在键盘 ↑/↓ 移动选中项时递增，避免鼠标点击可见行触发 ScrollView 跳动
    @Published private(set) var keyboardScrollTrigger: UInt64 = 0

    @Published private(set) var hasMore: Bool = false
    @Published private(set) var isLoadingPage: Bool = false
    @Published private(set) var totalCountText: String = ""
    @Published private(set) var emptyStateMessage: String = "暂无剪贴板历史"

    /// 是否存在任一搜索词或界面筛选条件
    var hasActiveFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || selectedTypeFilter != nil
            || pinnedFilterOnly
            || selectedTimePreset != nil
            || selectedAppSource != nil
            || selectedTagFilter != nil
    }

    // MARK: - 内部任务、分页状态与轻量预览缓存

    private var nextCursor: KeysetCursor?
    private var searchDebounceTask: Task<Void, Never>?
    private var loadPageTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var countTask: Task<Void, Never>?
    private var appSourcesTask: Task<Void, Never>?
    private var isPanelVisible: Bool = false

    /// 面板打开期间缓存最近访问的 24 条预览快照（面板关闭时立即清空释放内存）
    private var previewMemoryCache: [Int64: PreviewSnapshot] = [:]
    private var previewCacheOrder: [Int64] = []
    private let maxPreviewCacheCount = 24

    init(
        storage: any ClipStorageProtocol,
        searchService: any SearchServiceProtocol,
        pasteService: any PasteServiceProtocol,
        thumbnailCache: ThumbnailImageCache
    ) {
        self.storage = storage
        self.searchService = searchService
        self.pasteService = pasteService
        self.thumbnailCache = thumbnailCache
    }

    // MARK: - 窗口控制（定位模式与固定窗口）

    func setPositionMode(_ mode: PanelPositionMode) {
        guard positionMode != mode else { return }
        positionMode = mode
        PanelPositionStore.shared.mode = mode
        onPositionModeChanged?(mode)
        onToastMessage?("弹窗定位已切换为：\(mode.displayName)")
    }

    func toggleWindowPinned() {
        isWindowPinned.toggle()
        onWindowPinChanged?(isWindowPinned)
        onToastMessage?(isWindowPinned ? "已固定窗口（点击外部或粘贴后保持打开，可拖动位置）" : "已取消固定窗口")
    }

    // MARK: - 可视化筛选按钮控制

    func setTypeFilter(_ filter: ClipTypeFilter?) {
        guard selectedTypeFilter != filter else { return }
        selectedTypeFilter = filter
        reloadFromStart(rawQuery: searchText)
    }

    func togglePinnedFilter() {
        pinnedFilterOnly.toggle()
        reloadFromStart(rawQuery: searchText)
    }

    func setTimePreset(_ preset: TimeRangePreset?) {
        guard selectedTimePreset != preset else { return }
        selectedTimePreset = preset
        reloadFromStart(rawQuery: searchText)
    }

    func setAppSource(_ source: AppSource?) {
        guard selectedAppSource?.bundleID != source?.bundleID else { return }
        selectedAppSource = source
        reloadFromStart(rawQuery: searchText)
    }

    func setTagFilter(_ tag: ClipTag?) {
        guard selectedTagFilter?.id != tag?.id else { return }
        selectedTagFilter = tag
        reloadFromStart(rawQuery: searchText)
    }

    func resetAllFilters() {
        searchDebounceTask?.cancel()
        selectedTypeFilter = nil
        pinnedFilterOnly = false
        selectedTimePreset = nil
        selectedAppSource = nil
        selectedTagFilter = nil
        if !searchText.isEmpty {
            searchText = ""
        }
        reloadFromStart(rawQuery: "")
    }

    // MARK: - 面板生命周期

    /// 面板即将唤出：同步定位偏好、拉取来源应用与标签列表、加载首屏 50 条与异步总数
    func onPanelWillShow() {
        isPanelVisible = true
        positionMode = PanelPositionStore.shared.mode
        activeOverlay = nil
        inlineEditMode = nil
        inlineEditDraft = ""
        PointerHoverGate.shared.syncCurrentLocation()
        searchDebounceTask?.cancel()
        clearPreviewCache()
        if !isWindowPinned {
            selectedTypeFilter = nil
            pinnedFilterOnly = false
            selectedTimePreset = nil
            selectedAppSource = nil
            selectedTagFilter = nil
            if !searchText.isEmpty {
                searchText = ""
            }
        }
        refreshAppSourcesAsync()
        refreshTagsListAsync()
        reloadFromStart(rawQuery: searchText)
    }

    /// 面板已完全隐藏：取消在途任务并释放预览大图、大文本与列表状态，控制后台常驻内存
    func onPanelDidHide() {
        isPanelVisible = false
        activeOverlay = nil
        inlineEditMode = nil
        inlineEditDraft = ""
        searchDebounceTask?.cancel()
        loadPageTask?.cancel()
        previewTask?.cancel()
        countTask?.cancel()
        appSourcesTask?.cancel()

        activeQuery = SearchQuery(rawText: "")
        items = []
        tagsByClipID = [:]
        nextCursor = nil
        hasMore = false
        isLoadingPage = false
        selectedID = nil
        clearPreviewCache()
        previewStore.clear()
    }

    /// 后台离线 OCR 完成时实时刷新当前列表项与预览区
    func handleOCRCompleted(_ updated: ClipItem) {
        previewMemoryCache.removeValue(forKey: updated.id)
        guard isPanelVisible else { return }

        if let idx = items.firstIndex(where: { $0.id == updated.id }) {
            let old = items[idx]
            let previewSnippet = updated.ocrText.map { String($0.prefix(160)) }
            items[idx] = ClipListItem(
                id: old.id,
                type: old.type,
                previewText: old.previewText,
                sourceBundleID: old.sourceBundleID,
                sourceAppName: old.sourceAppName,
                lastUsedAt: old.lastUsedAt,
                isPinned: old.isPinned,
                thumbnailPath: old.thumbnailPath,
                imageWidth: old.imageWidth,
                imageHeight: old.imageHeight,
                title: updated.title,
                ocrPreview: previewSnippet,
                ocrStatus: updated.ocrStatus,
                pinShortcut: updated.pinShortcut
            )
        }

        if selectedID == updated.id {
            loadPreview(for: updated.id)
        }
    }

    private func refreshAppSourcesAsync() {
        appSourcesTask?.cancel()
        appSourcesTask = Task { [weak self] in
            guard let self else { return }
            if let sources = try? await self.storage.fetchAppSources(), !Task.isCancelled {
                self.availableAppSources = Array(sources.prefix(20))
            }
        }
    }

    func refreshTagsListAsync() {
        Task { [weak self] in
            guard let self else { return }
            if let tags = try? await self.storage.fetchAllTags() {
                self.availableTags = tags
                if let current = self.selectedTagFilter,
                   !tags.contains(where: { $0.id == current.id }) {
                    self.selectedTagFilter = nil
                }
            }
        }
    }

    private func loadTagsForClipsAsync(_ clipIDs: [Int64], merge: Bool) {
        guard !clipIDs.isEmpty else {
            if !merge { tagsByClipID = [:] }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if let fetched = try? await self.storage.fetchTags(forClipIDs: clipIDs) {
                if merge {
                    for (k, v) in fetched {
                        self.tagsByClipID[k] = v
                    }
                } else {
                    self.tagsByClipID = fetched
                }
            }
        }
    }

    // MARK: - 搜索与分页加载（统一走 SearchService，支持全量分页与异步封顶计数）

    private func scheduleSearchDebounced() {
        guard isPanelVisible else { return }
        searchDebounceTask?.cancel()
        let rawQuery = searchText

        searchDebounceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.reloadFromStart(rawQuery: rawQuery)
        }
    }

    /// 将搜索框手打语法与可视化筛选按钮条件合并为统一 SearchQuery
    private func buildEffectiveQuery(from rawQuery: String) -> SearchQuery {
        let parsed = searchService.parseQuery(rawQuery)

        var mergedApps = parsed.appFilters
        if let selectedApp = selectedAppSource,
           !mergedApps.contains(where: { $0.caseInsensitiveCompare(selectedApp.bundleID) == .orderedSame }) {
            mergedApps.append(selectedApp.bundleID)
        }

        let mergedType = parsed.typeFilter ?? selectedTypeFilter
        let mergedPinned = parsed.pinnedOnly || pinnedFilterOnly

        let mergedTimeRange: TimeRangeFilter? = {
            let uiRange = selectedTimePreset?.resolvedRange()
            switch (parsed.timeRange, uiRange) {
            case (nil, nil):
                return nil
            case (let a?, nil):
                return a
            case (nil, let b?):
                return b
            case (let a?, let b?):
                let start: TimeInterval? = {
                    switch (a.startTimestamp, b.startTimestamp) {
                    case (let x?, let y?): return max(x, y)
                    case (let x?, nil): return x
                    case (nil, let y?): return y
                    case (nil, nil): return nil
                    }
                }()
                let end: TimeInterval? = {
                    switch (a.endTimestamp, b.endTimestamp) {
                    case (let x?, let y?): return min(x, y)
                    case (let x?, nil): return x
                    case (nil, let y?): return y
                    case (nil, nil): return nil
                    }
                }()
                return TimeRangeFilter(startTimestamp: start, endTimestamp: end)
            }
        }()

        var mergedTags = parsed.tagFilters
        if let selectedTag = selectedTagFilter,
           !mergedTags.contains(where: { $0.caseInsensitiveCompare(selectedTag.name) == .orderedSame }) {
            mergedTags.append(selectedTag.name)
        }

        return SearchQuery(
            rawText: rawQuery,
            keywords: parsed.keywords,
            appFilters: mergedApps,
            typeFilter: mergedType,
            pinnedOnly: mergedPinned,
            timeRange: mergedTimeRange,
            tagFilters: mergedTags
        )
    }

    /// 从首页重新加载（首屏 50 条优先返回，总数异步统计）
    func reloadFromStart(rawQuery: String, preferredSelectedID: Int64? = nil) {
        loadPageTask?.cancel()
        countTask?.cancel()

        let effectiveQuery = buildEffectiveQuery(from: rawQuery)
        if activeQuery.keywords != effectiveQuery.keywords {
            clearPreviewCache()
        }
        activeQuery = effectiveQuery
        nextCursor = nil
        hasMore = false
        isLoadingPage = true

        loadPageTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.searchService.search(
                    query: effectiveQuery,
                    limit: Self.pageSize,
                    after: nil
                )
                guard !Task.isCancelled else { return }

                self.items = page.items
                self.nextCursor = page.nextCursor
                self.hasMore = page.hasMore
                self.isLoadingPage = false
                self.emptyStateMessage = effectiveQuery.isEmpty ? "暂无剪贴板历史" : "没有匹配的结果"
                self.restoreOrSelectFirst(preferredID: preferredSelectedID)
                self.loadTagsForClipsAsync(page.items.map(\.id), merge: false)

                self.refreshCountAsync(for: effectiveQuery)
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingPage = false
            }
        }
    }

    /// 滚动接近底部或方向键下移时加载下一页（无搜索词与有搜索词均支持 Keyset 分页）
    func loadNextPageIfNeeded(currentItem: ClipListItem? = nil) {
        guard hasMore, !isLoadingPage, let cursor = nextCursor else { return }

        if let currentItem,
           let index = items.firstIndex(where: { $0.id == currentItem.id }),
           index < max(0, items.count - 10) {
            return
        }

        let queryForPage = activeQuery
        isLoadingPage = true
        loadPageTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.searchService.search(
                    query: queryForPage,
                    limit: Self.pageSize,
                    after: cursor
                )
                guard !Task.isCancelled, self.activeQuery == queryForPage else { return }

                let existingIDs = Set(self.items.map(\.id))
                let uniqueNewItems = page.items.filter { !existingIDs.contains($0.id) }
                self.items.append(contentsOf: uniqueNewItems)
                self.nextCursor = page.nextCursor
                self.hasMore = page.hasMore
                self.isLoadingPage = false
                self.loadTagsForClipsAsync(uniqueNewItems.map(\.id), merge: true)
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingPage = false
            }
        }
    }

    /// 异步统计命中总数（超过 10,000 显示 "10,000+"）
    private func refreshCountAsync(for query: SearchQuery) {
        countTask?.cancel()
        countTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.searchService.count(query: query, cap: Self.countDisplayCap)
                guard !Task.isCancelled, self.activeQuery == query else { return }
                self.totalCountText = result.displayText
            } catch {
                // 计数统计失败不影响主流程
            }
        }
    }

    // MARK: - 选中与预览按需加载（0ms 缓存命中 + 后台预处理）

    func select(id: Int64?, fromKeyboard: Bool = false) {
        guard selectedID != id else { return }
        // 切换条目时自动退出就地编辑态并关闭弹窗
        if inlineEditMode?.clipID != id {
            inlineEditMode = nil
            inlineEditDraft = ""
        }
        activeOverlay = nil
        selectedID = id
        if fromKeyboard {
            keyboardScrollTrigger &+= 1
        }
        loadPreview(for: id)
    }

    func moveSelection(delta: Int) {
        guard !items.isEmpty else { return }

        let currentIndex: Int
        if let selectedID, let idx = items.firstIndex(where: { $0.id == selectedID }) {
            currentIndex = idx
        } else {
            currentIndex = 0
        }

        let targetIndex = max(0, min(items.count - 1, currentIndex + delta))
        let targetItem = items[targetIndex]
        PointerHoverGate.shared.syncCurrentLocation()
        select(id: targetItem.id, fromKeyboard: true)

        if delta > 0 && targetIndex >= max(0, items.count - 10) {
            loadNextPageIfNeeded(currentItem: targetItem)
        }
    }

    private func restoreOrSelectFirst(preferredID: Int64?) {
        if let preferredID, items.contains(where: { $0.id == preferredID }) {
            selectedID = preferredID
            loadPreview(for: preferredID)
        } else if let first = items.first {
            selectedID = first.id
            loadPreview(for: first.id)
        } else {
            selectedID = nil
            previewStore.clear()
        }
    }

    private func clearPreviewCache() {
        previewMemoryCache.removeAll()
        previewCacheOrder.removeAll()
    }

    private func storePreviewInCache(_ snapshot: PreviewSnapshot, for id: Int64) {
        previewMemoryCache[id] = snapshot
        previewCacheOrder.removeAll { $0 == id }
        previewCacheOrder.append(id)
        while previewCacheOrder.count > maxPreviewCacheCount {
            let evicted = previewCacheOrder.removeFirst()
            previewMemoryCache.removeValue(forKey: evicted)
        }
    }

    private func loadPreview(for id: Int64?) {
        previewTask?.cancel()

        guard let id else {
            previewStore.clear()
            return
        }

        if let cached = previewMemoryCache[id] {
            previewStore.update(snapshot: cached)
            return
        }

        let keywords = activeQuery.keywords
        let storage = self.storage

        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 使用 SQLite SUBSTR 仅读取预览所需前 20,001 字符，避免 1MB 大文本整块反序列化阻塞
                guard let detail = try await storage.fetchPreviewItem(
                    id: id,
                    maxTextChars: Self.maxPreviewCharacters
                ) else {
                    guard !Task.isCancelled else { return }
                    self.previewStore.clear()
                    return
                }
                guard !Task.isCancelled else { return }

                let snapshot: PreviewSnapshot
                switch detail.type {
                case .text, .richText:
                    let (nsAttributed, truncated) = await Task.detached(priority: .userInitiated) {
                        Self.buildPreviewNSAttributedText(for: detail, keywords: keywords)
                    }.value
                    guard !Task.isCancelled else { return }
                    snapshot = PreviewSnapshot(
                        detail: detail,
                        nsAttributedText: nsAttributed,
                        attributedOCRText: nil,
                        isTextTruncated: truncated,
                        image: nil,
                        fileEntries: []
                    )

                case .image:
                    let imageData = try await storage.loadBlobData(for: detail)
                    guard !Task.isCancelled else { return }
                    let (decodedImage, ocrAttributed): (NSImage?, AttributedString?) = await Task.detached(priority: .userInitiated) {
                        let img = imageData.flatMap { Self.decodeDownsampledPreviewImage(from: $0) }
                        let ocrAttr = Self.buildHighlightedText(detail.ocrText, keywords: keywords, monospaced: false)
                        return (img, ocrAttr)
                    }.value
                    guard !Task.isCancelled else { return }
                    snapshot = PreviewSnapshot(
                        detail: detail,
                        nsAttributedText: nil,
                        attributedOCRText: ocrAttributed,
                        isTextTruncated: false,
                        image: decodedImage,
                        fileEntries: []
                    )

                case .file:
                    let rawPaths = (detail.textContent ?? "")
                        .split(separator: "\n", omittingEmptySubsequences: true)
                        .map(String.init)
                    let entries: [PreviewFileEntry] = await Task.detached(priority: .userInitiated) {
                        let fm = FileManager.default
                        return rawPaths.map { path in
                            PreviewFileEntry(path: path, exists: fm.fileExists(atPath: path))
                        }
                    }.value
                    guard !Task.isCancelled else { return }
                    snapshot = PreviewSnapshot(
                        detail: detail,
                        nsAttributedText: nil,
                        attributedOCRText: nil,
                        isTextTruncated: false,
                        image: nil,
                        fileEntries: entries
                    )
                }

                guard !Task.isCancelled, self.selectedID == id else { return }
                self.storePreviewInCache(snapshot, for: id)
                self.previewStore.update(snapshot: snapshot)
            } catch {
                guard !Task.isCancelled else { return }
                self.previewStore.setLoading(false)
            }
        }
    }

    private nonisolated static func buildPreviewNSAttributedText(
        for detail: ClipItem,
        keywords: [String]
    ) -> (NSAttributedString, Bool) {
        let storedText = detail.textContent ?? ""
        let exceededLimit = storedText.count > maxPreviewCharacters
        let raw = exceededLimit ? String(storedText.prefix(maxPreviewCharacters)) : storedText
        let truncated = detail.isTextTruncatedInDatabase || exceededLimit

        let baseFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2.5

        let attributed = NSMutableAttributedString(
            string: raw,
            attributes: [
                .font: baseFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph
            ]
        )

        if !keywords.isEmpty && !raw.isEmpty {
            let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
            let ranges = HighlightRangeFinder.findRanges(in: raw, keywords: keywords)
            for range in ranges {
                let nsRange = NSRange(range, in: raw)
                attributed.addAttributes(
                    [
                        .font: boldFont,
                        .foregroundColor: NSColor.controlAccentColor
                    ],
                    range: nsRange
                )
            }
        }

        return (attributed, truncated)
    }

    private nonisolated static func buildHighlightedText(
        _ rawText: String?,
        keywords: [String],
        monospaced: Bool
    ) -> AttributedString? {
        guard let raw = rawText, !raw.isEmpty else { return nil }
        var attributed = AttributedString(raw)
        if !keywords.isEmpty {
            let ranges = HighlightRangeFinder.findRanges(in: raw, keywords: keywords)
            for range in ranges {
                if let attrRange = Range(range, in: attributed) {
                    attributed[attrRange].font = monospaced
                        ? .system(size: 12, weight: .bold, design: .monospaced)
                        : .system(size: 12, weight: .bold)
                    attributed[attrRange].foregroundColor = .accentColor
                }
            }
        }
        return attributed
    }

    /// 使用 ImageIO 后台预解码并下采样至预览区适配分辨率，避免 4K/5K 原图在主线程卡顿
    private nonisolated static func decodeDownsampledPreviewImage(from data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return NSImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPreviewImagePixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    // MARK: - 条目动作（供右键菜单、底部操作按钮条与快捷键统一调用）

    func performPrimaryActionOnSelected(asPlainText: Bool) {
        guard let selectedID else { return }
        pasteItem(id: selectedID, asPlainText: asPlainText)
    }

    func performQuickAction(at index: Int, asPlainText: Bool = false) {
        guard index >= 0, index < min(9, items.count) else { return }
        pasteItem(id: items[index].id, asPlainText: asPlainText)
    }

    func pasteItem(id: Int64, asPlainText: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let fullItem = try await self.storage.fetchItem(id: id) else { return }
                let outcome = try await self.pasteService.paste(
                    item: fullItem,
                    asPlainText: asPlainText,
                    beforeSynthesizingKey: { [weak self] in
                        if let awaitHidden = self?.onDismissAndAwaitHidden {
                            await awaitHidden()
                        } else {
                            self?.onDismissRequested?()
                        }
                    }
                )

                if outcome == .copiedWithoutAccessibilityPermission {
                    self.onPasteFallbackWithoutPermission?()
                }
            } catch {
                // 写入或粘贴异常时不崩溃，保持可重试
            }
        }
    }

    func copySelectedOnly() {
        guard let selectedID else { return }
        copyItemOnly(id: selectedID)
    }

    func copyItemOnly(id: Int64) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let fullItem = try await self.storage.fetchItem(id: id) else { return }
                _ = try await self.pasteService.copyOnly(item: fullItem)
                self.onToastMessage?("已复制到剪贴板")
                if !self.isWindowPinned {
                    self.onDismissRequested?()
                }
            } catch {
                // 写入失败时不强制关闭，便于用户重试
            }
        }
    }

    func copyOCRText(for id: Int64) {
        Task { [weak self] in
            guard let self else { return }
            guard let fullItem = try? await self.storage.fetchItem(id: id),
                  let ocrText = fullItem.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !ocrText.isEmpty else {
                self.onToastMessage?("该图片暂无可复制的 OCR 文字")
                return
            }

            if let onCopyPlainTextOnly = self.onCopyPlainTextOnly {
                onCopyPlainTextOnly(ocrText)
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(ocrText, forType: .string)
            }
            self.onToastMessage?("已复制截图 OCR 识别文字")
        }
    }

    func togglePinSelected() {
        guard let selectedID else { return }
        togglePin(id: selectedID)
    }

    func togglePin(id: Int64) {
        let currentPinned: Bool? = items.first(where: { $0.id == id })?.isPinned
            ?? (previewStore.snapshot?.detail.id == id ? previewStore.snapshot?.detail.isPinned : nil)
        guard let currentPinned else { return }

        let nextPinned = !currentPinned
        previewMemoryCache.removeValue(forKey: id)

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.storage.setPinned(id: id, isPinned: nextPinned)
                self.reloadFromStart(rawQuery: self.searchText, preferredSelectedID: id)
            } catch {
                // 静默忽略单次失败
            }
        }
    }

    func deleteSelected() {
        guard let selectedID else { return }
        deleteItem(id: selectedID)
    }

    func deleteItem(id: Int64) {
        previewMemoryCache.removeValue(forKey: id)

        Task { [weak self] in
            guard let self else { return }
            do {
                let deleted = try await self.storage.delete(id: id)
                guard deleted else { return }

                if let currentIdx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items.remove(at: currentIdx)
                    if self.selectedID == id {
                        if self.items.isEmpty {
                            self.selectedID = nil
                            self.previewStore.clear()
                        } else {
                            let nextIdx = min(currentIdx, self.items.count - 1)
                            let nextID = self.items[nextIdx].id
                            self.selectedID = nextID
                            self.loadPreview(for: nextID)
                        }
                    }
                }

                self.refreshCountAsync(for: self.activeQuery)
            } catch {
                // 静默忽略单次失败
            }
        }
    }

    // MARK: - v0.3.0 浮层弹窗、标签、别名热键与就地编辑

    func openTagPicker(for clipID: Int64) {
        select(id: clipID)
        refreshTagsListAsync()
        activeOverlay = .tagPicker(clipID: clipID)
    }

    func openAliasEditor(for clipID: Int64) {
        select(id: clipID)
        activeOverlay = .aliasEditor(clipID: clipID)
    }

    func closeOverlay() {
        activeOverlay = nil
    }

    func tags(for clipID: Int64) -> [ClipTag] {
        tagsByClipID[clipID] ?? []
    }

    func toggleTag(_ tag: ClipTag, on clipID: Int64) {
        let current = tagsByClipID[clipID] ?? []
        let currentlyAssigned = current.contains(where: { $0.id == tag.id })
        let nextAssigned = !currentlyAssigned

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.storage.setTagAssigned(clipID: clipID, tagID: tag.id, assigned: nextAssigned)
                let refreshed = try await self.storage.fetchTags(forClipIDs: [clipID])
                self.tagsByClipID[clipID] = refreshed[clipID] ?? []
                if self.selectedTagFilter != nil {
                    self.reloadFromStart(rawQuery: self.searchText, preferredSelectedID: clipID)
                }
            } catch {
                self.onToastMessage?("更新标签失败")
            }
        }
    }

    func createAndAssignTag(name: String, colorHex: String, to clipID: Int64) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                let tag = try await self.storage.createTag(name: trimmed, colorHex: colorHex)
                try await self.storage.setTagAssigned(clipID: clipID, tagID: tag.id, assigned: true)
                self.availableTags = (try? await self.storage.fetchAllTags()) ?? self.availableTags
                let refreshed = try await self.storage.fetchTags(forClipIDs: [clipID])
                self.tagsByClipID[clipID] = refreshed[clipID] ?? []
                self.onToastMessage?("已添加标签「\(tag.name)」")
            } catch {
                self.onToastMessage?("创建标签失败")
            }
        }
    }

    func saveAliasAndShortcut(for clipID: Int64, title: String, shortcut: String) {
        previewMemoryCache.removeValue(forKey: clipID)
        activeOverlay = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.storage.updateAliasAndShortcut(
                    id: clipID,
                    title: title,
                    pinShortcut: shortcut
                )
                self.reloadFromStart(rawQuery: self.searchText, preferredSelectedID: clipID)
                self.onToastMessage?("已保存别名与专属热键")
            } catch {
                self.onToastMessage?("保存别名失败")
            }
        }
    }

    /// 面板内按 ⌥+字母/数字 时触发绑定该热键的置顶条目粘贴
    func performPinShortcut(_ key: String) {
        Task { [weak self] in
            guard let self else { return }
            if let item = try? await self.storage.fetchItem(byPinShortcut: key) {
                self.pasteItem(id: item.id, asPlainText: false)
            }
        }
    }

    func beginInlineEdit(for clipID: Int64) {
        activeOverlay = nil
        select(id: clipID)

        Task { [weak self] in
            guard let self else { return }
            guard let detail = try? await self.storage.fetchItem(id: clipID) else { return }
            switch detail.type {
            case .text, .richText:
                let fullText = (try? await self.storage.loadFullText(for: detail)) ?? detail.textContent ?? ""
                self.inlineEditDraft = fullText
                self.inlineEditMode = .text(clipID: clipID, wasRichText: detail.type == .richText)
            case .image:
                self.inlineEditDraft = detail.ocrText ?? ""
                self.inlineEditMode = .ocr(clipID: clipID)
            case .file:
                self.onToastMessage?("文件引用不支持直接编辑路径，可点「别名」添加备注")
            }
        }
    }

    func cancelInlineEdit() {
        inlineEditMode = nil
        inlineEditDraft = ""
    }

    func saveInlineEdit(andPaste: Bool) {
        guard let mode = inlineEditMode else { return }
        let draft = inlineEditDraft

        Task { [weak self] in
            guard let self else { return }
            do {
                switch mode {
                case .text(let clipID, _):
                    let result = try await self.storage.updateTextContent(id: clipID, newText: draft)
                    switch result {
                    case .updated(let updated):
                        self.inlineEditMode = nil
                        self.inlineEditDraft = ""
                        self.previewMemoryCache.removeValue(forKey: clipID)
                        self.reloadFromStart(rawQuery: self.searchText, preferredSelectedID: updated.id)
                        if andPaste {
                            self.pasteItem(id: updated.id, asPlainText: false)
                        } else {
                            self.onToastMessage?("已保存修改并更新全文索引")
                        }
                    case .duplicateConflict(let existing):
                        self.inlineEditMode = nil
                        self.inlineEditDraft = ""
                        self.onToastMessage?("历史中已存在相同内容，已定位到该条目")
                        self.reloadFromStart(rawQuery: self.searchText, preferredSelectedID: existing.id)
                        if andPaste {
                            self.pasteItem(id: existing.id, asPlainText: false)
                        }
                    case .notFound:
                        self.inlineEditMode = nil
                        self.inlineEditDraft = ""
                    }

                case .ocr(let clipID):
                    _ = try await self.storage.updateOCRText(id: clipID, newOCRText: draft)
                    self.inlineEditMode = nil
                    self.inlineEditDraft = ""
                    self.previewMemoryCache.removeValue(forKey: clipID)
                    self.reloadFromStart(rawQuery: self.searchText, preferredSelectedID: clipID)
                    if andPaste {
                        self.copyOCRText(for: clipID)
                    } else {
                        self.onToastMessage?("已保存 OCR 纠错并更新全文索引")
                    }
                }
            } catch {
                self.onToastMessage?("保存编辑失败")
            }
        }
    }
}
