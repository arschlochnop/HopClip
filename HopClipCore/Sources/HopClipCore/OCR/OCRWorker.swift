// OCRWorker.swift
// 后台串行低优先级离线 OCR 调度器：新截图即时入队 + 历史未识别图片温和惰性补扫

import Foundation

/// 后台串行离线图片 OCR 调度器（并发度固定为 1，防止连续截图造成 CPU / 内存尖峰）
public actor OCRWorker {
    private let storage: any ClipStorageProtocol
    private let ocrService: any ImageOCRServiceProtocol
    private let settingsStore: OCRSettingsStore
    private let interItemDelayNanoseconds: UInt64
    private let onOCRCompleted: (@Sendable (ClipItem) -> Void)?

    private var pendingQueue: [Int64] = []
    private var queuedSet = Set<Int64>()
    private var isRunning = false
    private var workerTask: Task<Void, Never>?
    private var backfillTriggered = false

    public init(
        storage: any ClipStorageProtocol,
        ocrService: any ImageOCRServiceProtocol = VisionOCRService(),
        settingsStore: OCRSettingsStore = OCRSettingsStore(),
        interItemDelayNanoseconds: UInt64 = 120_000_000,
        onOCRCompleted: (@Sendable (ClipItem) -> Void)? = nil
    ) {
        self.storage = storage
        self.ocrService = ocrService
        self.settingsStore = settingsStore
        self.interItemDelayNanoseconds = interItemDelayNanoseconds
        self.onOCRCompleted = onOCRCompleted
    }

    /// 启动后台调度并在开启 OCR 时触发历史未识别图片补扫
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        if settingsStore.isEnabled && !backfillTriggered {
            backfillTriggered = true
            scheduleWorkerLoopIfNeeded()
        }
    }

    /// 停止后台调度任务
    public func stop() {
        isRunning = false
        workerTask?.cancel()
        workerTask = nil
    }

    /// 将新保存的图片条目加入串行识别队列（若 OCR 已关闭则跳过）
    public func enqueue(clipID: Int64) {
        guard isRunning, settingsStore.isEnabled else { return }
        guard queuedSet.insert(clipID).inserted else { return }
        pendingQueue.append(clipID)
        scheduleWorkerLoopIfNeeded()
    }

    /// 当用户在设置中重新开启 OCR 时，立即恢复未处理图片的补扫
    public func triggerBackfill() {
        guard isRunning, settingsStore.isEnabled else { return }
        backfillTriggered = true
        scheduleWorkerLoopIfNeeded()
    }

    /// 同步处理单条指定图片（供测试或按需立即识别使用）
    @discardableResult
    public func processImmediately(clipID: Int64) async -> ClipItem? {
        await processSingle(clipID: clipID)
    }

    // MARK: - 内部串行消费循环

    private func scheduleWorkerLoopIfNeeded() {
        guard isRunning, workerTask == nil else { return }
        workerTask = Task.detached(priority: .background) { [weak self] in
            await self?.runLoop()
        }
    }

    private func runLoop() async {
        defer { workerTask = nil }

        while isRunning && !Task.isCancelled {
            guard settingsStore.isEnabled else {
                pendingQueue.removeAll()
                queuedSet.removeAll()
                return
            }

            if let nextID = dequeueNext() {
                _ = await processSingle(clipID: nextID)
                if interItemDelayNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: interItemDelayNanoseconds)
                }
                continue
            }

            // 队列为空时，按批次拉取历史未识别图片做温和补扫
            let pendingBatch = (try? await storage.fetchPendingOCRImages(limit: 10)) ?? []
            if pendingBatch.isEmpty {
                return
            }

            var enqueuedAny = false
            for item in pendingBatch {
                if queuedSet.insert(item.id).inserted {
                    pendingQueue.append(item.id)
                    enqueuedAny = true
                }
            }
            if !enqueuedAny {
                return
            }
        }
    }

    private func dequeueNext() -> Int64? {
        guard !pendingQueue.isEmpty else { return nil }
        let id = pendingQueue.removeFirst()
        queuedSet.remove(id)
        return id
    }

    private func processSingle(clipID: Int64) async -> ClipItem? {
        guard let item = try? await storage.fetchItem(id: clipID),
              item.type == .image,
              item.ocrStatus == .pending else {
            return nil
        }

        guard let imageData = try? await storage.loadBlobData(for: item), !imageData.isEmpty else {
            return try? await storage.updateOCRResult(id: clipID, ocrText: nil, status: .emptyOrFailed)
        }

        do {
            let recognized = try await ocrService.recognizeText(fromImageData: imageData)
            let trimmed = recognized?.trimmingCharacters(in: .whitespacesAndNewlines)
            let status: OCRStatus = (trimmed?.isEmpty == false) ? .completed : .emptyOrFailed
            let updated = try await storage.updateOCRResult(id: clipID, ocrText: trimmed, status: status)
            if let updated {
                onOCRCompleted?(updated)
            }
            return updated
        } catch {
            // 识别失败标记为 emptyOrFailed，防止坏图导致无限重试循环
            return try? await storage.updateOCRResult(id: clipID, ocrText: nil, status: .emptyOrFailed)
        }
    }
}
