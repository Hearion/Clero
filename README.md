<img src="swift/Clero/AppIcon.png" alt="Clero 图标" width="96">

# Clero

**卸载干净、残留看得见、AI 和开发工具占了多少空间一目了然的 macOS 应用整理工具。**

原生 SwiftUI 应用 · 通用包，支持 Intel 和 Apple 芯片 · 没有账号、没有遥测，只在检查更新时访问 GitHub · 删除前先列出清单，移到废纸篓的都能恢复

[![Release](https://img.shields.io/github/v/release/Hearion/Clero?label=release&color=2ea043)](https://github.com/Hearion/Clero/releases)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black)
![Universal](https://img.shields.io/badge/Intel%20%2B%20Apple%20Silicon-universal-555)

![AI 与开发：左边按 AI 工具、本地模型和开发缓存列出占用，右边按安全程度拆开](docs/screenshots/ai-space.jpg)

## 安装

从 [Releases](https://github.com/Hearion/Clero/releases) 下载 `Clero-<版本>.dmg`，打开后把 Clero 拖进「应用程序」。

- 第一次打开时如果 macOS 提示无法验证开发者，到「系统设置 → 隐私与安全性」点「仍要打开」。
- Clero 会在一个页面里列出需要的权限。打开「完全磁盘访问权限」后才能扫描到 `~/Library` 里的全部关联文件；没授权时，会列出读不到的位置。
- 之后的版本在应用内更新：菜单「Clero → 检查更新…」，下载、校验后重新启动即可。

## 功能

- **应用程序**：列出已安装应用的图标、占用、上次打开时间和权限数量，可按第三方、不兼容（如 32 位）、长期未使用等筛选。卸载时连同偏好设置、缓存、容器和启动项一起删；也可以只**重置**数据、保留应用。专家模式下能同时勾选多个应用、逐个文件挑选。把应用拖进窗口就能预览它的移除内容；多个应用共用的偏好文件，只卸载其中一个时会保留。由安装器安装、归系统所有的应用（如 OneDrive、Office）交给维护代理处理，不必每次输入密码。
- **残留文件**：已删除应用留下、当前没有任何应用在用的文件，按来源分组，可勾选移除或加入排除列表。
- **AI 与开发**：Claude Code、Codex、Gemini CLI、Antigravity、OpenCode 的会话、日志和缓存，Ollama、Hugging Face、LM Studio 的本地模型，以及 npm、pnpm、Yarn、Bun、pip、uv、Cargo、Go、Xcode、Gradle、Playwright 等缓存。先出列表再逐项补上占用；每项按「可放心清理 / 可选清理 / 会话记录 / 未识别 / 受保护」分组。会话按项目或按月份归组，最近 24 小时内的不列入。工具正在运行时也能勾选，清理前 Clero 会问你，帮你退出这些程序，清理完再把 App 打开。
- **启动程序**：用户登录项、应用登录项、LaunchAgents 和 LaunchDaemons，显示所属应用和启用状态，可移除或跳到系统设置管理。
- **扩展**：安装文件、Safari / Chrome / Firefox / Opera 扩展、屏幕保护、设置面板、Internet 插件、小组件、快速查看和 Spotlight 插件，新出现的会有标记。旧版 Safari 扩展会连注册信息一起移除。
- **维护**：释放内存、释放可清除空间、时间机器快照瘦身、修复磁盘权限、刷新 DNS 缓存、加速邮件、重建「聚焦」索引。需要管理员权限的任务由维护代理执行，授权一次即可。
- **打开方式**：查看并修改各种文件类型的默认打开应用。
- **移除历史**：按日期记录每次移除，移到废纸篓的可以恢复到原位置，跨卷移动的也可以。
- **废纸篓提醒**：把应用拖进废纸篓时，提示检查它的关联文件；打开后台助手后，Clero 退出了也能提醒。
- **菜单栏**：关掉主窗口后仍可从菜单栏使用，并显示 CPU 读数。
- **外观**：简体中文界面，浅色、深色和跟随系统。

## 界面

| | |
| --- | --- |
| ![应用程序：每个应用的占用和关联文件，可逐项勾选](docs/screenshots/applications.jpg) | ![残留文件：已删除应用留下的文件，按来源分组](docs/screenshots/remains.jpg) |
| **应用程序**：占用、上次打开，以及按类别分组的关联文件 | **残留文件**：已删除应用留下的文件，按来源分组 |
| ![启动程序：登录项、启动代理和系统监控程序](docs/screenshots/startup.jpg) | ![维护：七项系统维护任务](docs/screenshots/maintenance.jpg) |
| **启动程序**：登录项、启动代理和系统监控程序，可直接启停 | **维护**：释放内存、刷新 DNS、重建索引等七项任务 |
| ![打开方式：各种文件类型的默认打开应用](docs/screenshots/open-with.jpg) | ![移除历史：按批次记录每次移除](docs/screenshots/history.jpg) |
| **打开方式**：查看和修改每种文件类型的默认应用 | **移除历史**：按批次记录，废纸篓里的可以恢复到原位置 |

## 安全

- 移除前总会列出完整清单，可以逐项取消；默认移到废纸篓，并记在「移除历史」里，可以恢复。
- 排除列表里的应用和文件不参与扫描和移除。
- AI 与开发页：设置、登录凭证、技能、插件和规则表不认识的内容只显示占用，不能勾选；会话记录和模型一律移到废纸篓，不受「永久删除」设置影响。
- 被正在运行的程序占用的项目，会先问你要不要退出它；没退出的程序，相关项目不会进入移除清单。
- 应用内更新会校验 SHA-256、代码签名、bundle id 和版本号，详见[发版与更新](docs/RELEASING.md)。

## 开发

需要 macOS 13 或更新版本，以及 Xcode 或 Xcode Command Line Tools。

```sh
zsh swift/build.sh        # 构建通用包到 build/Clero.app，并在本地签名
open build/Clero.app
```

`build.sh` 会同时编译两个架构，在 8 核机器上大约 1 分多钟。改界面时用 `swift build` 检查能否编译更快。回归测试在 `tools/` 下，每个脚本单独运行，例如：

```sh
zsh tools/run-ai-space-tests.sh
```

## 文档

- [开发说明](docs/DEVELOPMENT.md)：项目结构、全部回归测试和尚未验证的情况
- [发版与更新](docs/RELEASING.md)：打标签发布、Developer ID 签名与公证、应用内更新的校验
