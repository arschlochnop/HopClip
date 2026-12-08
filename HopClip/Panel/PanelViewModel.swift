// PanelViewModel.swift
// 历史面板状态管理：80ms 防抖、SearchService 全量搜索 + Keyset 分页（每页 50 条）、选中项按需预览、快捷键操作与隐藏时内存释放

import AppKit
import Foundation
import HopClipCore

/// 预览区展示的单条文件路径及其磁盘存在状态
struct PreviewFileEntry: Identifiable, Equatable {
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

/// 历史面板的核心视图模型
@MainActor
final class PanelViewModel: ObservableObject {
    /// 每页分页大小（SPEC 3.3：每页 50 条）
    static let pageSize: Int = 50
    /// 搜索输入防抖间隔（SPEC 3.3：80ms）
    static let searchDebounceNanoseconds: UInt64 = 80_000_000
    /// 右侧预览区文本最大渲染字符数（SPEC 4.5：前 2 万字符）
    static let maxPreviewCharacters: Int = 20_000
    /// 计数展示阈值（SPEC 3.4：超过 10,000 显示 "10,000+"）
    static let countDisplayCap: Int = 10_000

    // MARK: - 依赖

    private let storage: any ClipStorageProtocol
    private let searchService: any SearchServiceProtocol
    private let pasteService: any PasteServiceProtocol
    let thumbnailCache: ThumbnailImageCache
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
    @Published private(set) var selectedDetail: ClipItem?
    @Published private(set) var previewText: String?
    @Published private(set) var isPreviewTruncated: Bool = false
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var previewFileEntries: [PreviewFileEntry] = []
    @Published private(set) var isLoadingPreview: Bool = false

    @Published private(set) var hasMore: Bool = false
    @Published private(set) var isLoadingPage: Bool = false
    @Published private(set) var totalCountText: String = ""
    @Published private(set) var emptyStateMessage: String = "暂无剪贴板历史"

    // MARK: - 内部任务与分页状态

    private var nextCursor: KeysetCursor?
    private var searchDebounceTask: Task<Void, Never>?
    private var loadPageTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var countTask: Task<Void, Never>?
    private var isPanelVisible: Bool = false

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
        searchDebounceTask?.cancel()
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
        clearPreviewState()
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

    // MARK: - 选中与预览按需加载

    func select(id: Int64?) {
        guard selectedID != id else { return }
        selectedID = id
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
        select(id: targetItem.id)

        // 方向键接近尾部时自动续载下一页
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
            clearPreviewState()
        }
    }

    private func clearPreviewState() {
        selectedID = nil
        selectedDetail = nil
        previewText = nil
        isPreviewTruncated = false
        previewImage = nil
        previewFileEntries = []
        isLoadingPreview = false
    }

    private func loadPreview(for id: Int64?) {
        previewTask?.cancel()

        guard let id else {
            clearPreviewState()
            return
        }

        isLoadingPreview = true
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let detail = try await self.storage.fetchItem(id: id) else {
                    guard !Task.isCancelled else { return }
                    self.clearPreviewState()
                    return
                }
                guard !Task.isCancelled else { return }

                switch detail.type {
                case .text, .richText:
                    let storedText = detail.textContent ?? ""
                    let exceededPreviewLimit = storedText.count > Self.maxPreviewCharacters
                    let rendered = exceededPreviewLimit
                        ? String(storedText.prefix(Self.maxPreviewCharacters))
                        : storedText
                    let truncated = detail.isTextTruncatedInDatabase || exceededPreviewLimit

                    self.selectedDetail = detail
                    self.previewText = rendered
                    self.isPreviewTruncated = truncated
                    self.previewImage = nil
                    self.previewFileEntries = []
                    self.isLoadingPreview = false

                case .image:
                    let imageData = try await self.storage.loadBlobData(for: detail)
                    guard !Task.isCancelled else { return }
                    let decodedImage: NSImage? = await Task.detached(priority: .userInitiated) {
                        guard let imageData else { return nil }
                        return NSImage(data: imageData)
                    }.value
                    guard !Task.isCancelled else { return }

                    self.selectedDetail = detail
                    self.previewText = nil
                    self.isPreviewTruncated = false
                    self.previewImage = decodedImage
                    self.previewFileEntries = []
                    self.isLoadingPreview = false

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

                    self.selectedDetail = detail
                    self.previewText = nil
                    self.isPreviewTruncated = false
                    self.previewImage = nil
                    self.previewFileEntries = entries
                    self.isLoadingPreview = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingPreview = false
            }
        }
    }

    // MARK: - 键盘动作（粘贴、纯文本粘贴、快速粘贴、仅复制、置顶、删除）

    /// Enter / ⇧Enter：写回剪贴板 -> 关闭面板 -> CGEvent 模拟 ⌘V（无权限自动降级）
    func performPrimaryActionOnSelected(asPlainText: Bool) {
        guard let selectedID else { return }
        performPaste(itemID: selectedID, asPlainText: asPlainText)
    }

    /// ⌘1~⌘9：快速粘贴当前结果集的前 9 条（与滚动位置无关）
    func performQuickAction(at index: Int, asPlainText: Bool = false) {
        guard index >= 0, index < min(9, items.count) else { return }
        let targetID = items[index].id
        performPaste(itemID: targetID, asPlainText: asPlainText)
    }

    /// ⌘C：仅复制到剪贴板，不模拟粘贴，写回后关闭面板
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

        Task { [weak self] in
            guard let self else { return }
            do {
                let deleted = try await self.storage.delete(id: selectedID)
                guard deleted else { return }

                if let currentIdx = self.items.firstIndex(where: { $0.id == selectedID }) {
                    self.items.remove(at: currentIdx)
                    if self.items.isEmpty {
                        self.clearPreviewState()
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
