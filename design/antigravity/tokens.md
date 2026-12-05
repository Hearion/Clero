# Clero Design Tokens（第二套全新视觉系统）

这套视觉系统以 **“澄净冰青 × 精密器物感（Glacier Clarity）”** 为核心语言：
- 延续 macOS Sonoma / Sequoia 的原生层级（半透明侧边栏材质、一体化窗口工具栏、圆角药丸选中态、深色模式顶部微光描边与细发丝分隔线），确保界面看起来是地道精致的 Mac 应用而非网页。
- 用辨识度高、温和清透的 **冰青（Glacier Teal）** 建立 Clero（*clear / 澄净清理*）的品牌气质，同时严格区分「常规交互」「警示提醒」与「高危移除」的语义色彩。
- **全部正文、辅助说明与控件文字在浅色与深色模式下均经过 WCAG 2.1 AA（≥ 4.5:1）实测校核**（最低实测 5.08:1）。

---

## 1. 色彩系统（Colors）

### 1.1 表面与背景（Surfaces）

| Token | 浅色模式 (Light) | 深色模式 (Dark) | 用途 | SwiftUI / AppKit 映射建议 |
|---|---|---|---|---|
| `surface.sidebar` | `#ECEFF4` (建议配合系统模糊) | `#181B20` (建议配合系统模糊) | 左侧主导航栏底面 | `NSVisualEffectView(material: .sidebar, blendingMode: .behindWindow)`，可叠 2% 冰青微着色 |
| `surface.toolbar` | `rgba(248, 250, 252, 0.86)` | `rgba(26, 30, 36, 0.86)` | 一体化顶部工具栏 | `.toolbarBackground(.ultraThinMaterial, for: .windowToolbar)` |
| `surface.list` | `#FFFFFF` | `#1D2127` | 中栏主列表（应用列表、残留来源等） | `Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x1D2127))` |
| `surface.canvas` | `#F5F7FA` | `#16191E` | 右栏详情检查器底布、设置窗口侧栏 | `Color(nsColor: dynamic(light: 0xF5F7FA, dark: 0x16191E))` |
| `surface.card` | `#FFFFFF` | `#232830` | 详情分组卡片、指标卡、设置分组 | `Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x232830))` |
| `surface.control` | `#FFFFFF` | `#2B313B` | 次要按钮、输入框、下拉选择器底面 | `Color(nsColor: .controlBackgroundColor)` 或自定义 `dynamic` |
| `surface.control.hover` | `#F1F5F9` | `#343B47` | 次要按钮悬停态 | `hovering ? surfaceControlHover : surfaceControl` |
| `surface.inset` | `#EEF2F6` | `#171A20` | 搜索框、分段控件轨道、骨架底色 | `Color.primary.opacity(0.055)` |
| `surface.sheet` | `#F8FAFC` | `#1E2229` | 卸载确认面板、设置窗口主体 | `.sheet` + `.presentationBackground(...)` |
| `surface.scrim` | `rgba(15, 23, 34, 0.28)` | `rgba(0, 0, 0, 0.56)` | Sheet 弹窗背景遮罩 | 系统 `.sheet` 自动托管 |

### 1.2 文字与前景（Ink / Text）

| Token | 浅色模式 (Light) | 深色模式 (Dark) | 最低对比度（实测） | 用途 | SwiftUI 映射 |
|---|---|---|---|---|---|
| `ink.primary` | `#14191F` | `#F2F5F9` | 15.33:1 / 13.55:1 | 主标题、应用名称、关键数值 | `.foregroundStyle(Theme.inkPrimary)`（略优于默认纯黑，阅读更柔和） |
| `ink.secondary` | `#4E5968` | `#A6B1C0` | 6.17:1 / 6.82:1 | 副标题、次要说明、分组标题 | `.foregroundStyle(Theme.inkSecondary)` |
| `ink.tertiary` | `#5E6A78` | `#8E9BAA` | 5.14:1 / 5.23:1 | Bundle ID、路径、日期等元数据 | `.foregroundStyle(Theme.inkTertiary)`（避免系统 `.tertiary` 在深浅色下低于 4.5:1） |
| `ink.onAccent` | `#FFFFFF` | `#072125` | 5.08:1 / 7.80:1 | 主色填充按钮/胶囊上的文字 | 动态前景色，深色高亮青上使用深墨青字 |
| `ink.onDestructive` | `#FFFFFF` | `#FFFFFF` | 5.27:1 / 5.30:1 | 红色移除/卸载主按钮上的文字 | `.foregroundStyle(.white)` |

### 1.3 品牌强调与语义色（Brand & Semantic）

| Token | 浅色模式 (Light) | 深色模式 (Dark) | 对比度（实测） | 用途 | SwiftUI 映射 |
|---|---|---|---|---|---|
| `accent.fill` | `#0A7A84` | `#2AC4C2` | 5.08:1 / 7.80:1 | 主按钮、开关开启态、复选框填充、进度条 | `Asset Catalog` 中配置 `AccentColor`（并保留跟随系统强调色的可选开关） |
| `accent.text` | `#096E77` | `#3CD4D0` | 5.99:1 / 8.13:1 | 选中项图标与文字、可点击链接 | `Color("CleroAccentText")` |
| `accent.soft` | `#E3F3F4` | `#1A363B` | — | 列表选中行背景、侧栏激活胶囊、计数徽章 | `Theme.accentFill.opacity(light ? 0.12 : 0.22)` |
| `accent.softText` | `#065C64` | `#5DE5E1` | 6.76:1 / 8.42:1 | 冰青柔和底上的强调文字与图标 | `Color("CleroAccentSoftText")` |
| `destructive.fill` | `#CC2D30` | `#C83236` | 5.27:1 / 5.30:1 | 「卸载…」「移除所选…」「移到废纸篓」按钮 | `.tint(Theme.destructiveFill)` + `.buttonStyle(.borderedProminent)` |
| `destructive.text` | `#C8282B` | `#FF7577` | 5.53:1 / 5.69:1 | 危险操作文字、重置警告 | `Color("CleroDestructiveText")` |
| `destructive.soft` | `#FCECEC` | `#381D20` | — | 危险操作柔和提示底 | `Theme.destructiveFill.opacity(0.12)` |
| `caution.fill` | `#B45309` | `#F5BA58` | — | 磁盘权限警告图标、长期未使用提示 | `Color("CleroCaution")` |
| `caution.bg` | `#FEF4E6` | `#2F261A` | 6.69:1 / 8.53:1 | 权限提示条背景（文字 `#8A4304` / `#F5BA58`） | `RoundedRectangle` + 0.5pt 描边 |
| `success.text` | `#166E3E` | `#4ADE80` | 6.30:1 / 8.50:1 | 「已获准在后台运行」「已恢复」「已启用」状态 | `Color("CleroSuccess")` |

### 1.4 空间占用分段条色彩（Storage Breakdown Palette）

用于应用详情页的「空间构成条」（类 macOS 系统设置 → 储存空间），采用柔和但具区隔度的冷暖秩序色：

| 分类 | 浅色模式 | 深色模式 | 说明 |
|---|---|---|---|
| `storage.bundle` | `#0A7A84` | `#2AC4C2` | 应用程序本体（品牌冰青） |
| `storage.copy` | `#3B82F6` | `#60A5FA` | 应用程序副本（清晰蓝） |
| `storage.support` | `#6366F1` | `#818CF8` | 应用程序支持（靛蓝） |
| `storage.cache` | `#D97706` | `#FBBF24` | 系统缓存 / 日志（暖琥珀） |
| `storage.prefs` | `#64748B` | `#94A3B8` | 偏好设置与其他（中性石板灰） |

### 1.5 描边与分隔线（Borders & Hairlines）

| Token | 浅色模式 (Light) | 深色模式 (Dark) | 用途 | SwiftUI 映射 |
|---|---|---|---|---|
| `border.hairline` | `rgba(20, 25, 31, 0.09)` | `rgba(255, 255, 255, 0.09)` | 栏间分隔线、卡片外描边 | `Color(nsColor: .separatorColor)` 或 `0.5pt` stroke |
| `border.subtle` | `rgba(20, 25, 31, 0.06)` | `rgba(255, 255, 255, 0.06)` | 卡片内行分隔线 | `Divider().opacity(0.6)` |
| `border.control` | `rgba(20, 25, 31, 0.14)` | `rgba(255, 255, 255, 0.14)` | 按钮、输入框、复选框边框 | `0.5pt`–`1pt` strokeBorder |
| `border.specular` | `rgba(255, 255, 255, 0.85)` | `rgba(255, 255, 255, 0.07)` | 卡片/弹窗顶部内高光（macOS 立体光泽） | `.overlay(alignment: .top)` 1px 渐变线 |

---

## 2. 排版系统（Typography）

遵循 macOS 中文界面原生字体栈：`SF Pro Text` / `SF Pro Display` 搭配 `PingFang SC`（苹方简体），所有尺寸、容量、文件数、版本号与日期严格启用 **等宽数字（Tabular Figures）**。

| Token | 字号 / 行高 | 字重 | 特性 | 用途 | SwiftUI 映射 |
|---|---|---|---|---|---|
| `type.detailTitle` | `20pt / 26pt` | `600 (Semibold)` | `-0.015em` | 右栏详情主标题（应用名、来源名） | `.font(.system(size: 20, weight: .semibold))` |
| `type.sheetTitle` | `17pt / 23pt` | `600 (Semibold)` | `-0.01em` | 设置页标题、卸载确认面板标题 | `.font(.system(size: 17, weight: .semibold))` |
| `type.toolbarTitle` | `15pt / 20pt` | `600 (Semibold)` | `-0.01em` | 顶部一体化工具栏当前栏目名 | `.font(.system(size: 15, weight: .semibold))` |
| `type.metricValue` | `18pt / 22pt` | `600 (Semibold)` | `tabular-nums` | 详情指标数字（`101.3 MB`、`12`、`1 周前`） | `.font(.system(size: 18, weight: .semibold)).monospacedDigit()` |
| `type.body` | `13pt / 18pt` | `400 / 500` | — | 列表主名称、设置项标题、按钮文案 | `.font(.system(size: 13))` |
| `type.sectionHeader` | `11.5pt / 16pt` | `600 (Semibold)` | `+0.02em` | 侧栏分组标签、详情分组小标题 | `.font(.system(size: 11.5, weight: .semibold))` |
| `type.caption` | `11.5pt / 16pt` | `400 (Regular)` | `tabular-nums` | Bundle ID、文件路径、日期、辅助说明 | `.font(.system(size: 11.5))` |
| `type.mono` | `11.5pt / 16pt` | `400 (Regular)` | `SF Mono` | 文件完整路径、Bundle ID 详情展示 | `.font(.system(size: 11.5, design: .monospaced))` |

---

## 3. 间距、布局与尺寸（Spacing & Layout）

主窗口默认尺寸：**`1152 × 712 pt`**（支持 macOS 三栏分屏自适应）。采用 `4pt` 基础网格：

| Token | 数值 | 用途 |
|---|---|---|
| `space.1` | `4pt` | 图标与徽章紧凑间距、指标值与标签行距 |
| `space.2` | `8pt` | 按钮组间距、工具栏控件间距、行内元素间隔 |
| `space.3` | `12pt` | 卡片内边距（紧凑）、弹窗内段落间隔 |
| `space.4` | `16pt` | 详情页外边距、卡片间距、卡片标准内边距 |
| `space.5` | `20pt` | 详情顶部区域外距、设置内容区外距 |
| `space.6` | `24pt` | 确认面板外边距 |
| `layout.sidebarWidth` | `208pt` | 左侧导航栏（含底部设置区与品牌标志） |
| `layout.listWidth` | `404pt` | 中栏列表区（`minWidth: 360`, `idealWidth: 404`） |
| `layout.detailWidth` | `540pt` | 右栏详情检查器（自适应剩余宽度） |
| `layout.toolbarHeight` | `52pt` | 顶部一体化窗口工具栏高度 |
| `layout.subbarHeight` | `38pt` | 列表上方轻量筛选/模式条高度 |
| `layout.bottomBarHeight` | `50pt` | 底部操作汇总栏高度 |
| `layout.settingsModal` | `780 × 520pt` | 设置窗口尺寸（左栏 `192pt` + 右栏 `588pt`） |
| `layout.confirmModal` | `560 × 500pt` | 卸载确认面板尺寸 |

---

## 4. 圆角与阴影（Radii & Elevation）

全部圆角在 SwiftUI 中使用 `.continuous`（Squircle 连续曲率），消除几何圆角生硬折点。

| Token | 数值 | 用途 | SwiftUI 映射 |
|---|---|---|---|
| `radius.window` | `12pt` | 主窗口外框（macOS 系统默认） | 原生 `NSWindow` |
| `radius.sheet` | `12pt` | 设置弹窗、卸载确认面板 | 系统 `.sheet` |
| `radius.card` | `10pt` | 详情检查器分组卡片、指标卡 | `RoundedRectangle(cornerRadius: 10, style: .continuous)` |
| `radius.row` | `8pt` | 侧栏选中项、列表药丸选中态、提示横幅 | `RoundedRectangle(cornerRadius: 8, style: .continuous)` |
| `radius.control` | `7pt` | 按钮、搜索框、分段开关 | `RoundedRectangle(cornerRadius: 7, style: .continuous)` |
| `radius.checkbox` | `4.5pt` | 统一三态复选框（`16 × 16pt`） | `RoundedRectangle(cornerRadius: 4.5, style: .continuous)` |
| `radius.pill` | `999pt` | 计数徽章、状态胶囊、空间构成条 | `Capsule()` |

### 阴影层级（Elevation）

| Token | 浅色模式 | 深色模式 | 用途 |
|---|---|---|---|
| `shadow.card` | `0 1px 2px rgba(15,23,34,0.05), 0 0 0 0.5px rgba(20,25,31,0.08)` | `0 1px 2px rgba(0,0,0,0.28), inset 0 0.5px 0 rgba(255,255,255,0.07)` | 详情卡片与指标卡（轻浮不脏） |
| `shadow.control` | `0 0.5px 1px rgba(15,23,34,0.08)` | `0 1px 2px rgba(0,0,0,0.35), inset 0 0.5px 0 rgba(255,255,255,0.08)` | macOS 原生立体小按钮 |
| `shadow.sheet` | `0 22px 54px rgba(10,18,28,0.24), 0 4px 12px rgba(10,18,28,0.10)` | `0 24px 64px rgba(0,0,0,0.62), 0 0 0 0.5px rgba(255,255,255,0.14)` | 设置窗口、卸载确认面板 |
| `shadow.window` | `0 28px 72px rgba(12,20,30,0.22), 0 0 0 0.5px rgba(15,23,34,0.14)` | `0 32px 80px rgba(0,0,0,0.68), 0 0 0 0.5px rgba(255,255,255,0.12)` | 主窗口展示外框 |

---

## 5. SwiftUI 落地架构建议（对应 `Theme.swift`）

1. **三栏结构升级**：建议将当前 `HStack + HSplitView` 升级为 `NavigationSplitView`（或保留 `HSplitView` 搭配 `.windowToolbarStyle(.unified)` 与 `titleVisibility = .hidden`），让红黄绿交通灯自然融入半透明侧栏顶部，释放顶部纵向空间。
2. **动态语义 Token**：在 `Theme.swift` 中把现有仅有的 5 个颜色（`canvas / surface / card / hairline / caution`）扩展为完整的语义层级（`inkPrimary / inkSecondary / inkTertiary / accentFill / accentSoft / destructiveFill / storagePalette`），并在 Asset Catalog 定义 Light/Dark + High Contrast 变体，杜绝 `.tertiary` 导致的弱对比度问题。
3. **统一动效规范**：
   - 列表与侧栏选中切换：`Animation.easeOut(duration: 0.14)`
   - 扫描骨架 Shimmer：低幅度透明度脉冲（`0.45 ↔ 0.85`, `1.4s easeInOut`），遵循 `@Environment(\.accessibilityReduceMotion)` 时自动降级为静态柔和胶囊。
   - 详情分组展开 / 空间条变化：`.spring(response: 0.28, dampingFraction: 0.86)`。
4. **图标规范**：全部界面图标使用 SF Symbols 5/6（统一 `.medium` 字重与 `13pt–15pt` 光学尺寸），侧栏激活态切换 `.fill` 变体；完全避免 emoji 充当界面图标。
