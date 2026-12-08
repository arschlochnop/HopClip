# HopClip

原生 macOS（14+）无限历史剪贴板管理器，提供永久存储与全量毫秒级全文搜索。

> 详细产品与架构规格见 [SPEC.md](SPEC.md)。

## 目录结构

- `HopClipCore/`：本地 Swift Package，包含核心业务层（Storage 等）与单元测试，可直接用 `swift test` 运行测试。
- `HopClip/`：macOS 菜单栏 App 宿主（`LSUIElement = true`，无 App Sandbox）。
- `HopClip.xcodeproj`：薄 Xcode 工程，负责构建与打包 `HopClip.app`。

## 构建与测试

### 1. 运行核心层单元测试（SwiftPM / xcodebuild）

```bash
cd HopClipCore
swift test
# 或使用 xcodebuild：
xcodebuild -scheme HopClipCore -destination 'platform=macOS' test
```

> 若本机 `xcode-select` 指向 CommandLineTools，请在上述命令前加上 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。

### 2. 使用 xcodebuild 构建 App

```bash
xcodebuild -project HopClip.xcodeproj -scheme HopClip -configuration Debug build
```

> 若系统 `xcode-select` 指向 CommandLineTools，可显式指定 `DEVELOPER_DIR`：
> ```bash
> DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
>   xcodebuild -project HopClip.xcodeproj -scheme HopClip -configuration Debug build
> ```

## 本地数据目录

运行后数据默认保存在：

```text
~/Library/Application Support/HopClip/
├── hopclip.sqlite       # 主数据库（WAL 模式）
├── blobs/               # 大对象（按 hash 前两位分二级目录）
└── thumbnails/          # 图片缩略图（最长边 400px，按 hash 前两位分二级目录）
```
