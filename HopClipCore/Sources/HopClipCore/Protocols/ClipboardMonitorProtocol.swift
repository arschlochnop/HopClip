// ClipboardMonitorProtocol.swift
// 剪贴板监听层协议定义（解耦 NSPasteboard / NSWorkspace，便于单元测试）

import AppKit
import Foundation

/// 前台来源应用信息
public struct FrontmostAppInfo: Sendable, Equatable {
    public let bundleID: String?
    public let appName: String?

    public init(bundleID: String?, appName: String?) {
        self.bundleID = bundleID
        self.appName = appName
    }
}

/// 获取当前前台应用的抽象协议
@MainActor
public protocol FrontmostApplicationProviding: AnyObject {
    func frontmostApplication() -> FrontmostAppInfo?
}

/// 剪贴板读取抽象协议（封装 NSPasteboard 只读能力，便于单测注入 Mock）
@MainActor
public protocol PasteboardReading: AnyObject {
    var changeCount: Int { get }
    var types: [NSPasteboard.PasteboardType] { get }
    func string(forType dataType: NSPasteboard.PasteboardType) -> String?
    func data(forType dataType: NSPasteboard.PasteboardType) -> Data?
    func readFileURLs() -> [URL]
}

/// 忽略应用判断协议
public protocol IgnoredAppsProviding: Sendable {
    func isIgnored(bundleID: String?) -> Bool
}

/// 剪贴板监听器核心协议
@MainActor
public protocol ClipboardMonitorProtocol: AnyObject {
    /// 是否正在运行定时器轮询
    var isMonitoring: Bool { get }
    /// 是否处于"暂停记录"状态
    var isPaused: Bool { get }

    /// 启动 0.5s 轮询（启动时仅同步当前 changeCount，不回溯历史旧剪贴板）
    func start()

    /// 停止轮询
    func stop()

    /// 切换暂停/恢复状态（恢复时自动同步最新 changeCount，避免补录暂停期间复制的内容）
    func setPaused(_ paused: Bool)

    /// 标记指定 changeCount 为应用自身写入，后续轮询跳过该次变更
    func ignoreChangeCount(_ changeCount: Int)

    /// 在自身写入剪贴板期间包裹执行，自动记录写入后的 changeCount 防止重复入库
    func performSelfWrite(_ writeBlock: () throws -> Void) rethrows
}
