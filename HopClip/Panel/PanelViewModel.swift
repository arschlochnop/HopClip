// PanelViewModel.swift
// 历史面板状态管理：80ms 防抖、SearchService 全量搜索 + Keyset 分页、独立 PreviewStore 避免列表重绘、预览 LRU 缓存与后台图像下采样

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
    let attributedText: AttributedString?
    let isTextTruncated: Bool
    let image: NSImage?
    let fileEntries: [PreviewFileEntry]
}

/// 独立预览状态容器：只驱动 PreviewPaneView，加载完成时绝不触发左侧 ClipListView 与顶部 SearchBarView 重绘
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
    /// 右侧预览图片下采样最大边长（覆盖 2x Retina 440×400 预览区，防止 4K/5K 原图主线程卡顿）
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
    /// 粘贴前等待面板完全关闭并归还键盘焦点的异步回调
    var onDismissAndAwaitHidden: (() async -> Void)?
    /// 无辅助功能权限降级为“仅复制到剪贴板”时的提示回调
    var onPasteFallbackWithoutPermission: (() -> Void)?

    // MARK: - 发布状态

    @Published var searchText: String = "" {
        didSet {
            guard oldValue != searchText else { return }
            scheduleSearchDebounced()
        }
    }

    @Published private(set) var activeQuery: SearchQuery = SearchQuery(rawText: "")
    @Published private(set) var items: [ClipListItem] = []
    @Published private(set) var selectedID: Int64?
    /// 仅在键盘 ↑/↓ 移动选中项时递增，避免鼠标点击可见行触发 ScrollView 跳动
    @Published private(set) var keyboardScrollTrigger: UInt64 = 0

    @Published private(set) var hasMore: Bool = false
    @Published private(set) var isLoadingPage: Bool = false
    @Published private(set) var totalCountText: String = ""
    @Published private(set) var emptyStateMessage: String = "暂无剪贴板历史"

    // MARK: - 内部任务、分页状态与轻量预览缓存

    private var nextCursor: KeysetCursor?
    private var searchDebounceTask: Task<Void, Never>?
    private var loadPageTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var countTask: Task<Void, Never>?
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

    // MARK: - 面板生命周期

    /// 面板即将唤出：重置搜索词并立即拉取最新第一页 50 条与异步总数
    func onPanelWillShow() {
        isPanelVisible = true
        PointerHoverGate.shared.syncCurrentLocation()
        searchDebounceTask?.cancel()
        clearPreviewCache()
        if !searchText.isEmpty {
            searchText = ""
        }
        reloadFromStart(rawQuery: "")
    }

    /// 面板已完全隐藏：取消在途任务并释放预览大图、大文本与列表状态，控制后台常驻内存
    func onPanelDidHide() {
        isPanelVisible = false
        searchDebounceTask?.cancel()
        loadPageTask?.cancel()
        previewTask?.cancel()
        countTask?.cancel()

        activeQuery = SearchQuery(rawText: "")
        items = []
        nextCursor = nil
        hasMore = false
        isLoadingPage = false
        selectedID = nil
        clearPreviewCache()
        previewStore.clear()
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

    /// 从首页重新加载（首屏 50 条优先返回，总数异步统计）
    func reloadFromStart(rawQuery: String, preferredSelectedID: Int64? = nil) {
        loadPageTask?.cancel()
        countTask?.cancel()

        let parsedQuery = searchService.parseQuery(rawQuery)
        if activeQuery.keywords != parsedQuery.keywords {
            // 高亮关键词变更时失效文本预览缓存
            clearPreviewCache()
        }
        activeQuery = parsedQuery
        nextCursor = nil
        hasMore = false
        isLoadingPage = true

        loadPageTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.searchService.search(
                    query: parsedQuery,
                    limit: Self.pageSize,
                    after: nil
                )
                guard !Task.isCancelled else { return }

                self.items = page.items
                self.nextCursor = page.nextCursor
                self.hasMore = page.hasMore
                self.isLoadingPage = false
                self.emptyStateMessage = parsedQuery.isEmpty ? "暂无剪贴板历史" : "没有匹配的结果"
                self.restoreOrSelectFirst(preferredID: preferredSelectedID)

                // 首屏返回后再异步统计结果总数（超 10,000 显示 "10,000+"）
                self.refreshCountAsync(for: parsedQuery)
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
        // 键盘导航时记录当前鼠标静止坐标，避免列表滚动穿过静止光标时触发 hover 抢回选中项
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

        // 命中热缓存时 0ms 同步切换（来回点选丝滑无闪烁）
        if let cached = previewMemoryCache[id] {
            previewStore.update(snapshot: cached)
            return
        }

        let keywords = activeQuery.keywords
        let storage = self.storage

        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let detail = try await storage.fetchItem(id: id) else {
                    guard !Task.isCancelled else { return }
                    self.previewStore.clear()
                    return
                }
                guard !Task.isCancelled else { return }

                let snapshot: PreviewSnapshot
                switch detail.type {
                case .text, .richText:
                    // 在后台线程完成截断与高亮 AttributedString 构造，彻底释放主线程
                    let (attributed, truncated) = await Task.detached(priority: .userInitiated) {
                        Self.buildPreviewText(for: detail, keywords: keywords)
                    }.value
                    guard !Task.isCancelled else { return }
                    snapshot = PreviewSnapshot(
                        detail: detail,
                        attributedText: attributed,
                        isTextTruncated: truncated,
                        image: nil,
                        fileEntries: []
                    )

                case .image:
                    let imageData = try await storage.loadBlobData(for: detail)
                    guard !Task.isCancelled else { return }
                    let decodedImage: NSImage? = await Task.detached(priority: .userInitiated) {
                        guard let imageData else { return nil }
                        return Self.decodeDownsampledPreviewImage(from: imageData)
                    }.value
                    guard !Task.isCancelled else { return }
                    snapshot = PreviewSnapshot(
                        detail: detail,
                        attributedText: nil,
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
                        attributedText: nil,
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

    private nonisolated static func buildPreviewText(
        for detail: ClipItem,
        keywords: [String]
    ) -> (AttributedString, Bool) {
        let storedText = detail.textContent ?? ""
        let exceededLimit = storedText.count > maxPreviewCharacters
        let raw = exceededLimit ? String(storedText.prefix(maxPreviewCharacters)) : storedText
        let truncated = detail.isTextTruncatedInDatabase || exceededLimit

        var attributed = AttributedString(raw)
        if !keywords.isEmpty && !raw.isEmpty {
            let ranges = HighlightRangeFinder.findRanges(in: raw, keywords: keywords)
            for range in ranges {
                if let attrRange = Range(range, in: attributed) {
                    attributed[attrRange].font = .system(size: 12, weight: .bold, design: .monospaced)
                    attributed[attrRange].foregroundColor = .accentColor
                }
            }
        }
        return (attributed, truncated)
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

    // MARK: - 键盘动作（粘贴、纯文本粘贴、快速粘贴、仅复制、置顶、删除）

    func performPrimaryActionOnSelected(asPlainText: Bool) {
        guard let selectedID else { return }
        performPaste(itemID: selectedID, asPlainText: asPlainText)
    }

    func performQuickAction(at index: Int, asPlainText: Bool = false) {
        guard index >= 0, index < min(9, items.count) else { return }
        let targetID = items[index].id
        performPaste(itemID: targetID, asPlainText: asPlainText)
    }

    func copySelectedOnly() {
        guard let selectedID else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let fullItem = try await self.storage.fetchItem(id: selectedID) else { return }
                _ = try await self.pasteService.copyOnly(item: fullItem)
                self.onDismissRequested?()
            } catch {
                // 写入失败时不强制关闭，便于用户重试
            }
        }
    }

    private func performPaste(itemID: Int64, asPlainText: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let fullItem = try await self.storage.fetchItem(id: itemID) else { return }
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

    func togglePinSelected() {
        guard let selectedID,
              let index = items.firstIndex(where: { $0.id == selectedID }) else {
            return
        }
        let nextPinned = !items[index].isPinned
        previewMemoryCache.removeValue(forKey: selectedID)

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.storage.setPinned(id: selectedID, isPinned: nextPinned)
                self.reloadFromStart(rawQuery: self.searchText, preferredSelectedID: selectedID)
            } catch {
                // 静默忽略单次失败
            }
        }
    }

    func deleteSelected() {
        guard let selectedID else { return }
        previewMemoryCache.removeValue(forKey: selectedID)

        Task { [weak self] in
            guard let self else { return }
            do {
                let deleted = try await self.storage.delete(id: selectedID)
                guard deleted else { return }

                if let currentIdx = self.items.firstIndex(where: { $0.id == selectedID }) {
                    self.items.remove(at: currentIdx)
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

                self.refreshCountAsync(for: self.activeQuery)
            } catch {
                // 静默忽略单次失败
            }
        }
    }
}
