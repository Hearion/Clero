# Clero

Clero 是一款原生 macOS 应用整理工具，用 SwiftUI 和 AppKit 编写，默认界面为简体中文，支持浅色和深色外观。

它会找出应用安装时留下的偏好设置、缓存、容器和启动项等关联文件，删除前先列出所有要移除的项目。移到废纸篓的项目可以在“移除历史”中恢复。

## 功能

### 应用程序

- 扫描已安装应用，显示图标、名称、标识符、占用空间和上次打开时间。
- 筛选：第三方应用、所有应用、不兼容的应用（如 32 位）、已选应用、长期未使用的应用。
- 排序：名称、大小、日期、App 验证状态、权限数量。
- 右侧详情：按类别分组的关联文件，可逐项勾选。
- **卸载**：删除应用本体及其关联文件。由安装器安装、归系统所有的应用（如 OneDrive、Office）需要管理员权限：在权限页的“管理员授权”里安装维护代理，并在“完全磁盘访问权限”里打开 `local.clero.maintenance` 的开关后，由维护代理处理，不必每次输入密码；否则每次移除时输入管理员密码。维护代理是独立的系统服务，macOS 不把它算作 Clero，所以需要它自己的授权。
- **重置**：保留应用本体，只清除其数据。
- **专家模式**：可同时勾选多个应用，逐个文件选择后批量移除。
- 查看并撤销应用的隐私权限（如相机、辅助功能、完全磁盘访问）。
- 把应用拖进 Clero 窗口，可直接预览它的移除内容。
- 多个应用共用的偏好文件，只卸载其中一个时会保留。

### 残留文件

列出已删除应用留下、但当前没有任何已安装应用使用的文件，按来源分组，可勾选后移除，或加入排除列表。

### AI 与开发

统计 AI 编码工具（Claude Code、Codex、Gemini CLI、OpenCode）、本地模型（Ollama、Hugging Face、LM Studio）和开发缓存（npm、Yarn、pip、uv、Cargo、Xcode DerivedData 等）在用户目录里的占用，按安全程度分组：

- **可放心清理**：日志、缓存、旧版本运行时，会自动重新生成。
- **可选清理**：文件修改快照、输入历史、生成的图片、模型等，删掉会失去一些东西。
- **会话记录**：Claude Code 按项目、Codex 按月分组；最近 24 小时内的会话和项目的 memory 文件不会列入。
- **未识别 / 受保护**：设置、登录凭证、技能、插件，以及规则表不认识的内容，只显示占用，不能勾选。

工具正在运行时，只能清理旧会话等不受影响的项目。会话记录和模型一律移到废纸篓，不受“永久删除”设置影响。移除同样记在“移除历史”里，可以恢复。

### 启动程序

汇总用户登录项、应用程序登录项、启动代理（LaunchAgents）和系统监控程序（LaunchDaemons）。会显示所属应用和启用状态，可在访达中定位，也可移除启动项或跳转到系统设置的“登录项”中管理。

### 扩展

按类别列出安装文件、浏览器扩展（Safari、Chrome、Firefox、Opera）、屏幕保护程序、设置面板、Internet 插件、小组件、快速查看和 Spotlight 插件。新增项目会有标记，可移除或加入排除列表。旧版 Safari 扩展会同时移除它的注册信息。

App 内置的系统扩展不在这里单独列出，而是作为该 App 的关联文件显示。

### 维护

提供七项系统维护任务：释放 RAM、释放可清除空间、时间机器快照瘦身、修复磁盘权限、刷新 DNS 缓存、加速邮件、为“聚焦”重建索引。需要管理员权限的任务（刷新 DNS、重建索引、修复磁盘权限）由维护代理 `local.clero.maintenance` 执行，它在第一次使用时经管理员授权安装到 `/Library/LaunchDaemons` 和 `/Library/PrivilegedHelperTools`。本地签名的构建每次更新或重新构建后都要重新授权安装；Developer ID 签名的构建只在维护代理本身有变化时才需要。

### 打开方式

查看各种文件类型的默认打开应用，可按支持的应用数量、种类、扩展名或默认应用排序，也可修改默认应用。

### 移除历史

按日期记录每次移除的内容。移到废纸篓的项目可以恢复到原位置，跨卷移动的也可以。

### 废纸篓提醒与后台助手

把应用拖进废纸篓时，Clero 会提示检查它的关联文件。打开“废纸篓后台助手”后，Clero 退出了也能继续提醒。后台助手以登录项的形式运行。

### 设置

| 分区 | 内容 |
| --- | --- |
| 通用 | 显示系统应用、专家模式 |
| 扫描位置 | 额外的扫描目录，以及是否扫描系统共用文件夹 |
| 排除列表 | 不参与扫描和移除的应用、文件 |
| 移除 | 移除方式（移到废纸篓或永久删除）、未使用应用提醒、移除摘要 |
| 提醒与助手 | 菜单栏入口（关闭主窗口后仍可用）、废纸篓提醒、后台助手 |
| 磁盘访问权限 | 检查主应用和后台助手的完全磁盘访问权限，并列出无法读取的位置 |
| 软件更新 | 当前版本、手动检查更新、自动检查开关；下载、检查完整性并重新启动完成更新 |
| 高级 | 判定“长期未使用”的时长、外观、恢复默认设置 |

没有完全磁盘访问权限时，部分位置无法扫描。Clero 会列出这些位置，授权后可以重新扫描。

## 本地构建

需要 macOS 13 或更新版本，以及 Xcode 或 Xcode Command Line Tools。

```sh
zsh swift/build.sh
open "build/Clero.app"
```

构建脚本会生成包含废纸篓后台助手的通用包（Intel 和 Apple Silicon），并在本地签名后做校验。

### 软件更新

Clero 从本仓库 GitHub Releases 的最新正式版获取更新（草稿和预发布版本不算）。开着“自动检查更新”时，Clero 运行期间每天最多检查一次，发现新版本会弹窗提醒，可以选择查看、稍后或跳过此版本。菜单“Clero → 检查更新…”可以随时手动检查。

安装前会依次检查：

- 完整性：下载文件的 SHA-256 与同一个 Release 附带的 `.sha256` 一致，且 `codesign --verify --deep --strict` 通过
- 包内应用的 bundle id 与当前应用一致，且版本号更新
- 仅当当前应用用 Developer ID 签名时：新版本必须来自同一个 Team ID。本地签名（ad hoc）的应用没有 Team ID，这一项会跳过

前两项只能发现下载损坏或文件不完整，不能证明更新来自谁：`.sha256` 和安装包放在同一个 Release 里，本地签名也谁都能生成。所以本地签名的构建无法证明更新的发布者，更新的可信程度等同于这个 GitHub 仓库的 Release；要验证发布者，需要用 Developer ID 签名发布。

全部通过后，点“重新启动以更新”，Clero 退出，退出时启动一个小脚本替换原应用并重新打开。替换失败时会放回旧版本。退出被取消时（例如维护任务还在运行）不会替换，需要再点一次。Clero 所在的文件夹必须可写；从隔离位置（App Translocation）运行时不能自动更新。

## 发布新版本

`.github/workflows/release.yml` 负责打包和发布：

```sh
git tag v0.2.0
git push origin v0.2.0
```

推送 `v*` 标签后，工作流会：

1. 把标签里的版本号写进两个 Info.plist，构建号用提交数
2. 运行 `swift/build.sh` 构建通用包
3. 生成安装用的 `Clero-<版本>.dmg`（打开后把 Clero 拖进“应用程序”）、应用内更新用的 `Clero-<版本>.zip`，以及各自的 `.sha256`
4. 创建 GitHub Release，附上这些文件，并自动生成发布说明。同一个标签再次运行时，会覆盖已有 Release 里的文件

在 Actions 页面手动运行（workflow_dispatch）只打包，产物作为 workflow artifact 下载，不创建 Release。

默认是本地签名（ad hoc），指定要求固定为 bundle id，所以更新后完全磁盘访问权限仍然有效。代价是：bundle id 不是身份，本机上任何用同一个 bundle id 做本地签名的程序都满足这条要求，会继承 Clero 已获得的完全磁盘访问权限。这只适合自己构建自己用；对外分发的版本建议用 Developer ID 签名。配置下列仓库 Secrets 后，会改用 Developer ID 签名并公证：

| Secret | 说明 |
| --- | --- |
| `MACOS_CERTIFICATE` | Developer ID Application 证书（.p12）的 base64 |
| `MACOS_CERTIFICATE_PASSWORD` | .p12 的密码 |
| `APPLE_ID` / `APPLE_TEAM_ID` / `APPLE_APP_PASSWORD` | 公证用的 Apple ID、Team ID 和 App 专用密码 |

注意：从本地签名切换到 Developer ID 后，签名身份变了，用户需要重新授予一次完全磁盘访问权限。并且旧版本（本地签名）可以更新到 Developer ID 版本，但反过来不行。

## 项目结构

```
.github/workflows/release.yml 打包与发布工作流
swift/
  build.sh                    构建脚本
  Clero/
    Sources/                  应用源代码（SwiftUI / AppKit）
    Native/                   启动项相关的 C 互操作代码
    MaintenanceAgent/         以 root 运行的维护代理
    Packaging/                DMG 打包脚本，以及手动重新生成 AssistantIcon.png、dmg-background.tiff 的脚本
    Package.swift             SwiftPM 清单（不含维护代理；发布构建用 build.sh）
    AppIcon.svg / .png        应用图标
    Info.plist                主应用配置
    TrashAssistant-Info.plist 废纸篓后台助手配置
tools/                        回归测试
```

## 回归测试

```sh
zsh tools/run-app-discovery-tests.sh
zsh tools/run-leftover-attribution-tests.sh
zsh tools/run-removal-history-tests.sh
zsh tools/run-startup-source-tests.sh
zsh tools/run-extension-tracking-tests.sh
zsh tools/run-browser-extension-tests.sh
zsh tools/run-default-application-inventory-tests.sh
zsh tools/run-scanner-location-tests.sh
zsh tools/run-scan-access-report-tests.sh
zsh tools/run-trash-assistant-recovery-test.sh
```

- 后台助手回归需要在 macOS 图形登录会话中运行。脚本先直接运行助手（`--verify-recovery`），验证检查请求没有得到主应用确认时，助手会保留这条提醒，并在主应用随后正常启动时把提醒连同原路径交给它，废纸篓里的项目保持不动。之后它会使用专用登录项和临时 HFS+ 测试卷，验证这些流程：系统启动助手、发现新移入废纸篓的应用、通过 Launch Services 交接检查请求、注销登录项后助手退出。恢复回归分别用临时 APFS 和 HFS+ 测试卷。
- 浏览器扩展回归在临时 HFS+ 测试卷上，验证旧版 Safari 扩展文件和注册信息的移除、重试和恢复。
- 启动项回归只注册专用的测试夹具。
- 需要挂载测试卷的回归把夹具放在 `~/Library/Caches/clero-tests/`，结束后自动清理。

## 尚未验证

- 拒绝完全磁盘访问后的行为：在 Intel 测试机上撤销授权后，测试进程仍能读取受测路径，没能复现“读取被拒绝”的情况。
- Apple Silicon 实机运行：arm64 签名校验已通过，但还没在实机上启动和运行过。
