# 发版与更新

## 发一个新版本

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

## 应用内更新怎么校验

Clero 从本仓库 GitHub Releases 的最新正式版获取更新（草稿和预发布版本不算）。开着“自动检查更新”时，Clero 运行期间每天最多检查一次，发现新版本会弹窗提醒，可以选择查看、稍后或跳过此版本。菜单“Clero → 检查更新…”可以随时手动检查。

安装前会依次检查：

- 完整性：下载文件的 SHA-256 与同一个 Release 附带的 `.sha256` 一致，且 `codesign --verify --deep --strict` 通过
- 包内应用的 bundle id 与当前应用一致，且版本号更新
- 仅当当前应用用 Developer ID 签名时：新版本必须来自同一个 Team ID。本地签名（ad hoc）的应用没有 Team ID，这一项会跳过

前两项只能发现下载损坏或文件不完整，不能证明更新来自谁：`.sha256` 和安装包放在同一个 Release 里，本地签名也谁都能生成。所以本地签名的构建无法证明更新的发布者，更新的可信程度等同于这个 GitHub 仓库的 Release；要验证发布者，需要用 Developer ID 签名发布。

全部通过后，点“重新启动以更新”，Clero 退出，退出时启动一个小脚本替换原应用并重新打开。替换失败时会放回旧版本。退出被取消时（例如维护任务还在运行）不会替换，需要再点一次。Clero 所在的文件夹必须可写；从隔离位置（App Translocation）运行时不能自动更新。
