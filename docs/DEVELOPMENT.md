# 开发说明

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

每个脚本只编译它要测的源文件，可以单独运行：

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
zsh tools/run-ai-space-tests.sh
zsh tools/run-ai-space-growth-tests.sh
zsh tools/run-agent-leftovers-tests.sh
zsh tools/run-disk-space-tests.sh
zsh tools/run-installer-tests.sh
zsh tools/run-trash-assistant-recovery-test.sh
```

- 后台助手回归需要在 macOS 图形登录会话中运行。脚本先直接运行助手（`--verify-recovery`），验证检查请求没有得到主应用确认时，助手会保留这条提醒，并在主应用随后正常启动时把提醒连同原路径交给它，废纸篓里的项目保持不动。之后它会使用专用登录项和临时 HFS+ 测试卷，验证这些流程：系统启动助手、发现新移入废纸篓的应用、通过 Launch Services 交接检查请求、注销登录项后助手退出。恢复回归分别用临时 APFS 和 HFS+ 测试卷。
- 浏览器扩展回归在临时 HFS+ 测试卷上，验证旧版 Safari 扩展文件和注册信息的移除、重试和恢复。
- 启动项回归只注册专用的测试夹具。
- 需要挂载测试卷的回归把夹具放在 `~/Library/Caches/clero-tests/`，结束后自动清理。

## 尚未验证

- Cursor、Windsurf、TRAE、OrbStack、Colima、llama.cpp、Whisper 等来源的路径按公开资料写成，没在装有它们的机器上核对过；TRAE 的目录名把握最低。
- 结束遗留开发服务器的流程只有解析和判定有测试，实际发信号的路径没在真机上跑过。
- 清空废纸篓经 `osascript` 让“访达”执行，第一次会弹出“自动化”授权；签名后的正式包里这条授权提示和失败提示还没在真机上走过。

- 拒绝完全磁盘访问后的行为：在 Intel 测试机上撤销授权后，测试进程仍能读取受测路径，没能复现“读取被拒绝”的情况。
- Apple Silicon 实机运行：arm64 签名校验已通过，但还没在实机上启动和运行过。
