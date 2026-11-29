# 四叶草 App 双开器

macOS 上的 App 多开工具。把任意 App 拖进窗口，自动生成带编号的副本（微信01、微信02…），副本与原 App 可同时运行、登录不同账号。

![界面截图](docs/screenshot.jpg)

## 下载

- [GitHub Releases（下载最新 DMG）](https://github.com/277383761/siyecao-app-duplicator/releases/latest)
- 当前版本：v1.2.4（macOS 12+，Apple Silicon）

## 功能

- **拖拽生成**：把 `.app` 拖到窗口或程序坞图标上，自动生成「原名01 / 原名02…」
- **单击启动**：点击网格中的图标直接打开副本
- **右键菜单**：打开 / 在访达中显示 / 删除副本
- **统一收纳**：所有副本都放在「应用程序/四叶草多开」，不污染应用程序根目录；旧版本散落的副本会在启动时自动迁移
- **按 App 分组**：每个 App 独占一行，原版固定在行首并带「原版」标记；原版只展示、可直接启动，不移动也不提供删除入口，副本排在后面
- **启动台式网格**：搜索、运行状态、悬停高亮，空间全部用于展示已多开的 App
- **两类多开方式**
  - 普通 App（如微信）：生成真正独立的副本，修改 Bundle ID 并重新签名，拥有独立 Dock 图标
  - Electron App（QQ、CodeBuddy CN、Trae CN 等）：生成兼容启动器，用独立 `--user-data-dir` 启动第二个实例，避免改签名后被自身校验终止

## 系统要求

- macOS 12 及以上
- 当前构建为 Apple Silicon（arm64）；Intel Mac 可在 `build.sh` 中调整 `-target` 后自行编译

## 使用

1. 打开「四叶草双开器」
2. 把任意 App 拖进窗口，或点击底部胶囊选择 App
3. 生成后，在网格中单击副本图标即可启动

首次打开若提示“无法验证开发者”，右键点 App → 打开；或执行：

```bash
xattr -dr com.apple.quarantine /Applications/四叶草双开器.app
```

## 从源码构建

需要安装 Xcode Command Line Tools：

```bash
xcode-select --install
./build.sh
```

产物位于：`build/四叶草双开器.app`

## 目录结构

```
Sources/Duplicator.swift    复制 App、修改 Bundle ID、重签名
Sources/Launcher.swift      QQ / CodeBuddy 兼容启动器
Sources/ContentView.swift   启动台式界面与副本管理
Sources/AppMain.swift       应用入口、拖入处理
Resources/Info.plist        应用配置
scripts/make_icon.swift     图标生成
build.sh                    编译脚本
```

## 已知限制

- 通过 App Store 安装且带收据校验的 App 可能无法多开，建议使用官网版本。
- Electron 应用（QQ、CodeBuddy、Trae CN 等）会校验签名，副本采用启动器方式：依赖原 App，不能移动或删除原 App；第二个账号的窗口在 Dock 中仍显示原 App 图标（由签名归属决定）。
- CodeBuddy CN 的登录凭据存放在系统钥匙串（`CodeBuddy CN Safe Storage`），不会随 `--user-data-dir` 隔离。请**先启动原版，再启动副本**分别登录，否则可能串号；需要彻底隔离时，请使用独立 macOS 用户或虚拟机。
- 应用若带强防篡改校验，副本可能无法启动。

## 打赏

如果这个工具帮到了你，可以请作者喝杯奶茶：

![微信收款码](docs/donate_qr.png)
