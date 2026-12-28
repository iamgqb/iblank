# Repository Guidelines

## 目录与职责

iblank 从 `iblank/main.swift` 启动，`AppController` 连接各模块。

- `iblank/App/` 管理应用生命周期、偏好设置和全局快捷键。
- `iblank/Launcher/` 负责应用索引、搜索排序、算式解析和主面板交互。
- `iblank/Views/` 存放 AppKit 视图和设置窗口。
- `iblank/Clipboard/` 处理剪贴板采集、回写和 SQLite 明文存储。
- `iblank/Translation/` 处理翻译请求和 API Key 的本机存取。
- `iblankTests/` 存放 XCTest 用例。手动复测见[验收记录](Docs/验收.md)。
- 修改图标时编辑 `Design/Spacebar.svg`，运行 `xcrun swift Scripts/GenerateIcon.swift` 更新 `iblank/Resources/Assets.xcassets/`。

## 本地开发与构建

使用 macOS 26 和完整版 Xcode。调试前退出已运行的 iblank，避免争用快捷键。在仓库根目录运行 `open iblank.xcodeproj`，选 `iblank` 方案和「我的 Mac」，按 ⌘ R 启动。

| 命令 | 用途 |
| --- | --- |
| `./Scripts/test.sh` | 运行 Debug 测试 |
| `./Scripts/test.sh --optimized` | 使用独立宿主运行 Release 测试 |
| `./Scripts/build.sh` | 构建 Release 应用，校验签名并生成 `dist/iblank.zip` |
| `./Scripts/benchmark.sh` | 测量常驻开销和搜索耗时，默认静置 300 秒。加 `--images` 单独测试图片预览 |

## Swift 风格

使用 Swift 5 语言模式和 4 个空格缩进。类型用 `UpperCamelCase`，方法和属性用 `lowerCamelCase`。项目未配置专用格式化或静态检查工具，沿用相邻代码风格。只在主线程更新 AppKit 视图。索引扫描、图标加载和数据库操作沿用各自的后台队列。

## 测试与隐私

测试文件按 `<模块>Tests.swift` 命名，方法名描述预期行为，如 `testClipboardAliasPrefixBeatsAppNamesAndAppearsOnce`。项目未设覆盖率门槛。修复缺陷时补充回归测试，提交前运行两种测试配置。

使用命名剪贴板、临时偏好和测试库。模拟翻译响应，给设置窗口注入 `loginStatus`，避免系统将登录项指向测试宿主。不要读写真实剪贴板或暴露 API Key。

## 记录设计变化

先看[设计原则](Docs/设计原则.md)。操作变化同步更新 [README](README.md)。出现歧义时，把触发步骤、决定和回归用例写进[迭代记录](Docs/迭代记录.md)。

## 提交与拉取请求

每次提交聚焦一项变更，中文标题用动词开头，如「修复剪贴板别名前缀排序」。PR 说明原因、验证步骤和结果，链接相关问题。界面改动附模拟数据截图。不要提交 `.build/`、`dist/` 或 Xcode 用户配置。
