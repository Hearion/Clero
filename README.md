# Clero

Clero 是面向 macOS 的原生应用整理工具，使用 SwiftUI 和 AppKit，默认界面为简体中文。

- 扫描已安装应用及关联文件，提供移除预览、废纸篓恢复和移除记录。
- 查看残留文件、启动项、浏览器扩展和默认应用。

## 本地构建

需要 macOS 13 或更新版本，以及 Xcode 或 Xcode Command Line Tools。

```sh
zsh swift/build.sh
open "build/Clero.app"
```

构建脚本输出包含后台废纸篓助手的 Intel 和 Apple Silicon 通用包，并执行本地签名校验。

## 回归测试

```sh
zsh tools/run-extension-tracking-tests.sh
zsh tools/run-app-discovery-tests.sh
zsh tools/run-trash-assistant-recovery-test.sh
zsh tools/run-startup-source-tests.sh
zsh tools/run-removal-history-tests.sh
zsh tools/run-default-application-inventory-tests.sh
zsh tools/run-leftover-attribution-tests.sh
zsh tools/run-browser-extension-tests.sh
zsh tools/run-scanner-location-tests.sh
zsh tools/run-scan-access-report-tests.sh
```

后台助手回归需要 macOS 图形登录会话。测试使用专用登录项和临时 HFS+ 测试卷，验证系统启动助手、检测新移入废纸篓的应用、通过 Launch Services 交接检查请求，以及注销登录项后助手退出。恢复回归分别使用临时 APFS 和 HFS+ 测试卷。启动项回归只注册专用夹具。

浏览器扩展回归在临时 HFS+ 测试卷上验证旧版 Safari 扩展文件和注册条目的移除、重试及恢复。

需要挂载测试卷的三项回归把夹具放在 `~/Library/Caches/clero-tests/`，结束后自动清理。

扫描位置与权限回归使用临时目录验证读取受限的提示，以及恢复访问后重新扫描的流程。

应用源代码位于 `swift/Clero/Sources/`。启动项使用的 macOS 互操作代码位于 `swift/Clero/Native/`。
