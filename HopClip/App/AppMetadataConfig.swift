// AppMetadataConfig.swift
// 集中定义 HopClip 应用元信息，供 MacAppShell（更新检查、关于窗口、诊断反馈）共享

import Foundation
import MacAppShellCore

enum AppShellConfig {
    static let metadata = AppMetadata(
        appName: "HopClip",
        tagline: "macOS 无限历史剪贴板管理器 —— 永久存储与全量毫秒级全文搜索",
        repository: "arschlochnop/HopClip",
        copyright: "Copyright © 2026 arschlochnop",
        licenseName: "MIT License",
        licenseText: mitLicenseText,
        releaseAssetPrefix: "HopClip",
        appBundleName: "HopClip.app",
        privacyNote: "除主动检查 GitHub Releases 更新外不产生任何网络请求，全部剪贴板数据仅保存在本机。"
    )

    private static let mitLicenseText = """
    MIT License

    Copyright (c) 2026 arschlochnop

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
    """
}
