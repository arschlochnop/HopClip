// SettingsView.swift
// 标准 macOS 设置窗口与控制器（顶部标签页：通用 / 隐私 / 存储 / 更新 / 关于，不做自定义皮肤）

import AppKit
import HopClipCore
import KeyboardShortcuts
import MacAppShell
import MacAppShellCore
import SwiftUI

/// 管理单实例 macOS 标准设置窗口的控制器
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let viewModel: SettingsViewModel
    private var window: NSWindow?

    init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    func show() {
        viewModel.refreshAllStatus()

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hostingController = NSHostingController(rootView: SettingsView(viewModel: viewModel))
        let newWindow = NSWindow(contentViewController: hostingController)
        newWindow.title = "HopClip 设置"
        newWindow.styleMask = [.titled, .closable]
        newWindow.isReleasedWhenClosed = false
        newWindow.setContentSize(NSSize(width: 560, height: 470))
        newWindow.center()
        newWindow.delegate = self

        self.window = newWindow
        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

/// 标准 macOS 顶部标签页设置主视图（集成 MacAppShell 的开机自启、更新与关于/诊断组件）
struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        TabView {
            GeneralSettingsTab(viewModel: viewModel)
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }

            PrivacySettingsTab(viewModel: viewModel)
                .tabItem {
                    Label("隐私", systemImage: "hand.raised")
                }

            StorageSettingsTab(viewModel: viewModel)
                .tabItem {
                    Label("存储", systemImage: "externaldrive")
                }

            UpdateSettingsView(updater: viewModel.updater)
                .tabItem {
                    Label("更新", systemImage: "arrow.triangle.2.circlepath")
                }

            AboutSettingsTab(viewModel: viewModel)
                .tabItem {
                    Label("关于", systemImage: "info.circle")
                }
        }
        .frame(width: 560, height: 470)
    }
}

// MARK: - 1. 通用标签页（快捷键自定义、MacAppShell 开机自启、辅助功能权限）

private struct GeneralSettingsTab: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section("快捷键与面板") {
                KeyboardShortcuts.Recorder("呼出剪贴板历史面板：", name: .toggleHistoryPanel)
                Picker("面板弹出位置：", selection: $viewModel.panelPositionMode) {
                    ForEach(PanelPositionMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(viewModel.panelPositionMode.menuDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("面板外观：", selection: $viewModel.panelAppearanceMode) {
                    ForEach(PanelAppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("图片搜索（离线 OCR）") {
                Toggle("自动离线识别截图文字并加入全文搜索", isOn: $viewModel.isOfflineOCREnabled)
                Text("基于 macOS 原生 Vision 引擎在本地后台低优先级识别中英文，不上传任何图片。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("启动") {
                LaunchAtLoginToggle("登录 macOS 时自动启动 HopClip", controller: viewModel.launchAtLoginController)
            }

            Section("辅助功能权限") {
                HStack {
                    Label(
                        viewModel.isAccessibilityTrusted ? "已授权（支持自动模拟 ⌘V 粘贴）" : "未授权（当前降级为仅复制到剪贴板）",
                        systemImage: viewModel.isAccessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(viewModel.isAccessibilityTrusted ? Color.green : Color.orange)

                    Spacer()

                    if !viewModel.isAccessibilityTrusted {
                        Button("打开系统设置") {
                            viewModel.openAccessibilitySettings()
                        }
                    }

                    Button("刷新") {
                        viewModel.refreshAccessibilityStatus()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 2. 隐私标签页（忽略应用列表管理）

private struct PrivacySettingsTab: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("HopClip 会自动跳过密码管理器标记的敏感内容（Concealed / Transient / AutoGenerated），以及以下忽略列表中的应用。")
                .font(.caption)
                .foregroundStyle(.secondary)

            List {
                ForEach(viewModel.ignoredBundleIDs, id: \.self) { bundleID in
                    HStack(spacing: 10) {
                        Image(nsImage: AppIconCache.shared.icon(forBundleID: bundleID))
                            .resizable()
                            .frame(width: 20, height: 20)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                        VStack(alignment: .leading, spacing: 1) {
                            Text(viewModel.displayName(forBundleID: bundleID))
                                .font(.system(size: 13))
                            Text(bundleID)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            viewModel.removeIgnoredBundleID(bundleID)
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("从忽略列表移除")
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))

            HStack(spacing: 8) {
                TextField("手动输入 Bundle ID（如 com.example.app）", text: $viewModel.manualBundleIDInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        viewModel.addManualIgnoredBundleID()
                    }

                Button("添加") {
                    viewModel.addManualIgnoredBundleID()
                }
                .disabled(viewModel.manualBundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack {
                Button("选择应用…") {
                    viewModel.pickAppToIgnore()
                }

                Spacer()

                Button("恢复默认列表") {
                    viewModel.resetIgnoredAppsToDefaults()
                }
            }
        }
        .padding(16)
    }
}

// MARK: - 3. 存储标签页（统计、可选清理策略、JSON 导出、清空历史）

private struct StorageSettingsTab: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var showClearSheet: Bool = false
    @State private var includePinnedWhenClearing: Bool = false

    var body: some View {
        Form {
            Section("存储统计") {
                if let stats = viewModel.stats {
                    LabeledContent("历史总条数") {
                        Text("\(stats.totalCount.formatted()) 条（含置顶 \(stats.pinnedCount.formatted()) 条）")
                            .monospacedDigit()
                    }
                    LabeledContent("数据库占用") {
                        Text(formatBytes(stats.databaseBytes))
                            .monospacedDigit()
                    }
                    LabeledContent("大对象（blobs）") {
                        Text(formatBytes(stats.blobsBytes))
                            .monospacedDigit()
                    }
                    LabeledContent("缩略图（thumbnails）") {
                        Text(formatBytes(stats.thumbnailsBytes))
                            .monospacedDigit()
                    }
                    LabeledContent("合计磁盘占用") {
                        Text(formatBytes(stats.totalDiskBytes))
                            .fontWeight(.medium)
                            .monospacedDigit()
                    }
                } else {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在统计…")
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button("刷新统计") {
                        viewModel.refreshStats()
                    }
                    .disabled(viewModel.isLoadingStats)

                    Button("在访达中打开数据目录") {
                        viewModel.openDataDirectoryInFinder()
                    }
                }
            }

            Section {
                Toggle("按保留天数自动清理", isOn: $viewModel.maxAgeEnabled)
                if viewModel.maxAgeEnabled {
                    HStack {
                        Text("保留最近")
                        TextField("", value: $viewModel.maxAgeDays, format: .number)
                            .frame(width: 72)
                            .textFieldStyle(.roundedBorder)
                        Text("天内的非置顶记录")
                    }
                }

                Toggle("按最大条数自动清理", isOn: $viewModel.maxCountEnabled)
                if viewModel.maxCountEnabled {
                    HStack {
                        Text("最多保留")
                        TextField("", value: $viewModel.maxItemCount, format: .number)
                            .frame(width: 96)
                            .textFieldStyle(.roundedBorder)
                        Text("条非置顶记录")
                    }
                }

                if viewModel.maxAgeEnabled || viewModel.maxCountEnabled {
                    Button("立即执行清理") {
                        viewModel.runRetentionCleanupNow()
                    }
                    .disabled(viewModel.isWorkingOnStorage)
                }
            } header: {
                Text("可选清理策略（默认关闭，永不删除）")
            } footer: {
                Text("清理策略始终跳过置顶条目。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("数据管理") {
                HStack {
                    Button("导出为 JSON…") {
                        viewModel.exportJSONWithSavePanel()
                    }
                    .disabled(viewModel.isWorkingOnStorage)

                    Spacer()

                    Button("清空历史…", role: .destructive) {
                        includePinnedWhenClearing = false
                        showClearSheet = true
                    }
                    .disabled(viewModel.isWorkingOnStorage)
                }

                if let feedback = viewModel.storageOperationFeedback {
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showClearSheet) {
            ClearHistoryConfirmSheet(
                includePinned: $includePinnedWhenClearing,
                onCancel: {
                    showClearSheet = false
                },
                onConfirm: {
                    showClearSheet = false
                    viewModel.clearHistory(includePinned: includePinnedWhenClearing)
                }
            )
        }
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }
}

// MARK: - 5. 关于与诊断标签页（MacAppShell AboutView + DiagnosticsButtonsView）

private struct AboutSettingsTab: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                AboutView(
                    metadata: AppShellConfig.metadata,
                    extraDiagnostics: viewModel.extraDiagnostics,
                    onCheckForUpdates: {
                        Task {
                            await viewModel.updater.check(userInitiated: true, presentAlert: true)
                        }
                    }
                )

                Divider()
                    .padding(.horizontal, 28)

                VStack(spacing: 8) {
                    Text("支持与诊断（不包含任何剪贴板内容）")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    DiagnosticsButtonsView(
                        metadata: AppShellConfig.metadata,
                        extraFields: viewModel.extraDiagnostics
                    )
                }
                .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// 清空历史确认弹窗（默认保留置顶项，提供“同时删除置顶项”勾选框）
private struct ClearHistoryConfirmSheet: View {
    @Binding var includePinned: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("确认清空剪贴板历史？")
                .font(.headline)

            Text("清空操作不可撤销，关联的大对象与图片缩略图也会一并从磁盘移除。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("同时删除置顶项", isOn: $includePinned)
                .font(.system(size: 13))

            HStack {
                Spacer()
                Button("取消") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("确认清空", role: .destructive) {
                    onConfirm()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
