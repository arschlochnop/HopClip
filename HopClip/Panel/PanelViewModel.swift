// PanelViewModel.swift
// 历史面板状态管理：80ms 防抖、Keyset 懒加载分页（每页 50 条）、选中项按需预览、快捷键操作与隐藏时内存释放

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
    private let clipboardWriter: ClipboardWriter
    let thumbnailCache: ThumbnailImageCache
    var onDismissRequested: (() -> Void)?

    // MARK: - 发布状态

    @Published var searchText: String = "" {
        didSet {
            guard oldValue != searchText else { return }
            scheduleSearchDebounced()
        }
    }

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
        clipboardWriter: ClipboardWriter,
        thumbnailCache: ThumbnailImageCache
    ) {
        self.storage = storage
        self.clipboardWriter = clipboardWriter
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
        reloadFromStart(query: "")
    }

    /// 面板已完全隐藏：取消在途任务并释放预览大图、大文本与列表状态，控制后台常驻内存
    func onPanelDidHide() {
        isPanelVisible = false
        searchDebounceTask?.cancel()
        loadPageTask?.cancel()
        previewTask?.cancel()
        countTask?.cancel()

        items = []
        nextCursor = nil
        hasMore = false
        isLoadingPage = false
        clearPreviewState()
    }

    // MARK: - 搜索与分页加载

    private func scheduleSearchDebounced() {
        guard isPanelVisible else { return }
        searchDebounceTask?.cancel()
        let query = searchText

        searchDebounceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.reloadFromStart(query: query)
        }
    }

    /// 从首页重新加载列表（无搜索词走 Keyset 分页；阶段 3 中 >=3 字符先接入阶段 1 FTS5 基础搜索，完整搜索语法在阶段 4 替换）
    func reloadFromStart(query: String, preferredSelectedID: Int64? = nil) {
        loadPageTask?.cancel()
        countTask?.cancel()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        nextCursor = nil
        hasMore = false
        isLoadingPage = true

        loadPageTask = Task { [weak self] in
            guard let self else { return }
            do {
                if trimmed.isEmpty {
                    let page = try await self.storage.fetchPage(limit: Self.pageSize, after: nil)
                    guard !Task.isCancelled else { return }
                    self.items = page.items
                    self.nextCursor = page.nextCursor
                    self.hasMore = page.hasMore
                    self.isLoadingPage = false
                    self.emptyStateMessage = "暂无剪贴板历史"
                    self.restoreOrSelectFirst(preferredID: preferredSelectedID)
                    self.refreshTotalCountAsync()
                } else if trimmed.count >= 3 {
                    // 阶段 3 临时复用阶段 1 的 FTS5 trigram 基础检索；完整 SearchService（含 1~2 字 LIKE 与过滤语法）在阶段 4 接入
                    let results = try await self.storage.searchFTSTrigram(term: trimmed, limit: Self.pageSize)
                    guard !Task.isCancelled else { return }
                    self.items = results
                    self.nextCursor = nil
                    self.hasMore = false
                    self.isLoadingPage = false
                    self.emptyStateMessage = "没有匹配的结果"
                    self.totalCountText = Self.formatCount(results.count)
                    self.restoreOrSelectFirst(preferredID: preferredSelectedID)
                } else {
                    // 1~2 字符在阶段 4 接入 LIKE 早停查询；阶段 3 先基于首页做轻量提示性过滤
                    let page = try await self.storage.fetchPage(limit: Self.pageSize, after: nil)
                    guard !Task.isCancelled else { return }
                    let lower = trimmed.lowercased()
                    let filtered = page.items.filter { item in
                        item.previewText.lowercased().contains(lower)
                            || (item.sourceAppName?.lowercased().contains(lower) ?? false)
                    }
                    self.items = filtered
                    self.nextCursor = nil
                    self.hasMore = false
                    self.isLoadingPage = false
                    self.emptyStateMessage = "没有匹配的结果"
                    self.totalCountText = Self.formatCount(filtered.count)
                    self.restoreOrSelectFirst(preferredID: preferredSelectedID)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingPage = false
            }
        }
    }

    /// 滚动接近列表底部时加载下一页（Keyset 分页，每次最多再读 50 条）
    func loadNextPageIfNeeded(currentItem: ClipListItem? = nil) {
        guard hasMore, !isLoadingPage, let cursor = nextCursor else { return }
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        if let currentItem,
           let index = items.firstIndex(where: { $0.id == currentItem.id }),
           index < max(0, items.count - 10) {
            return
        }

        isLoadingPage = true
        loadPageTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.storage.fetchPage(limit: Self.pageSize, after: cursor)
                guard !Task.isCancelled else { return }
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

    /// 异步统计历史总数（不阻塞首屏 50 条展示，超过 10,000 显示 "10,000+"）
    private func refreshTotalCountAsync() {
        countTask?.cancel()
        countTask = Task { [weak self] in
            guard let self else { return }
            do {
                let total = try await self.storage.totalCount()
                guard !Task.isCancelled else { return }
                self.totalCountText = Self.formatCount(total)
            } catch {
                // 计数统计失败不影响主流程
            }
        }
    }

    static func formatCount(_ count: Int) -> String {
        if count > countDisplayCap {
            return "10,000+"
        }
        return "\(count.formatted()) 条"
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

        // 用方向键向下滚动接近尾部时，自动触发下一页懒加载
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

    // MARK: - 键盘动作（复制/粘贴、置顶、删除）

    /// Enter / ⇧Enter：阶段 3 先执行“写回剪贴板 + 记录使用次数 + 关闭面板”（模拟 ⌘V 粘贴在阶段 5 接入）
    func performPrimaryActionOnSelected(asPlainText: Bool) {
        guard let selectedID else { return }
        performPrimaryAction(itemID: selectedID, asPlainText: asPlainText, recordUsage: true)
    }

    /// ⌘1~⌘9：快速操作当前结果集的前 9 条（与滚动位置无关）
    func performQuickAction(at index: Int, asPlainText: Bool = false) {
        guard index >= 0, index < min(9, items.count) else { return }
        let targetID = items[index].id
        performPrimaryAction(itemID: targetID, asPlainText: asPlainText, recordUsage: true)
    }

    /// ⌘C：仅复制到剪贴板，不触发粘贴，写回后关闭面板
    func copySelectedOnly() {
        guard let selectedID else { return }
        performPrimaryAction(itemID: selectedID, asPlainText: false, recordUsage: false)
    }

    private func performPrimaryAction(itemID: Int64, asPlainText: Bool, recordUsage: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let fullItem = try await self.storage.fetchItem(id: itemID) else { return }
                try await self.clipboardWriter.write(
                    item: fullItem,
                    asPlainText: asPlainText,
                    recordUsage: recordUsage
                )
                self.onDismissRequested?()
            } catch {
                // 写入失败时不强制关闭，便于用户重试
            }
        }
    }

    /// ⌘P：置顶 / 取消置顶当前条目，并立即刷新排序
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
                self.reloadFromStart(query: self.searchText, preferredSelectedID: selectedID)
            } catch {
                // 静默忽略单次失败
            }
        }
    }

    /// ⌘⌫：删除当前选中条目，并自动选中相邻条目
    func deleteSelected() {
        guard let selectedID,
              let index = items.firstIndex(where: { $0.id == selectedID }) else {
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let deleted = try await self.storage.delete(id: selectedID)
                guard deleted else { return }

                // 从当前列表移除并选中相邻项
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

                if self.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.refreshTotalCountAsync()
                } else {
                    self.totalCountText = Self.formatCount(self.items.count)
                }
            } catch {
                // 静默忽略单次失败
            }
        }
    }
}
