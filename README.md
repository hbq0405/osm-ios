# OSM iOS / iPadOS

OneStop Media（OSM）官方原生 iOS / iPadOS 客户端，基于 **Swift 6 + SwiftUI** 构建，主打**手机端零转码原生硬解**与一站式随身影院管理体验。

## 核心特性

### 1. 双引擎原生硬解播放（`OSMPlayer`）
- **主力引擎 — AetherEngine（默认）**：基于 FFmpeg 解复用 + Apple **VideoToolbox 硬件解码**（H.264 / HEVC Main10 / AV1）与 `dav1d` 兜底，支持原生 **HDR10 / HLG / Dolby Vision** 直出、Dolby Atmos、蓝光 `.iso`（读取 OSM `BlurayPlaylist`），以及外挂/内封文本与 PGS 图形字幕。
- **可选字幕内核 — MPVKit（`libmpv`）**：播放器顶部支持**一键热切换**至 `libmpv + hwdec=videotoolbox + libass`，满足高复杂度动漫 ASS 特效字幕与冷门容器需求。
- **115 直链 302 零转码适配**：统一客户端 `User-Agent` 全程跟随 302 重定向透传，同时 `X-Emby-Token` 严格仅发往 OSM 源站不外泄。
- **完整 OSM 独家播控能力**：
  - 片头 / 广告贴片 / 下集预告 / 片尾彩色进度区间与一键/自动跳过
  - 内置高帧率弹幕渲染层（Canvas 绘制）
  - 实时硬解诊断 HUD（展示 VideoToolbox 硬解状态、音频管线、动态范围）
  - 分季「第 N 音轨序号锁定」（切集/重启自动沿用，与 `etkn-tv` 对齐）
  - 字幕时间偏移调节、长按 2× 倍速、播放进度心跳上报

### 2. 原生视觉与双端自适应（`OSMDesignSystem`）
- **OSM 翡翠玻璃美学**：深石墨暗底 + OSM 翡翠松石绿强调色，支持跟随服务端主题色与 OLED 纯黑模式。
- **iPhone**：4 + 1 悬浮玻璃胶囊底栏 + 右侧独立圆形全局搜索入口。
- **iPad**：原生 `NavigationSplitView` 侧栏工作台 + 自适应多列网格。

### 3. OSM 专属协议对齐（`OSMCore`）
- 统一 `X-Emby-Token` 认证（Keychain 加密存放，不落盘密码），支持多服务器与多账号切换。
- 支持 OSM **Cloudflare HTTPS 动态端口自动跟踪**与服务器身份校验（`direct.<host>` / `direct-<host>` / 同主机换端口）。
- 接入 `/api/tv/Users/{user_id}/Home/Events` 前台 **SSE 实时更新**。
- 管理员自动解锁 Bento 容器负载仪表盘、订阅/洗版总览，以及通过 `/api/tv/auth/browser-session` 免登桥接的低频管理后台工作台。

## 目录结构

```text
.
├── project.yml                  # XcodeGen 工程配置（iOS 17.4+, iPhone + iPad）
├── Packages/
│   ├── OSMCore/                 # 纯 Swift 网络、协议模型、Keychain、SSE、路由与单元测试
│   ├── OSMDesignSystem/         # 翡翠玻璃主题色板、海报/续播/Bento 组件
│   └── OSMPlayer/               # AetherEngine + MPVKit 双硬解后端、弹幕与字幕层
├── OSMApp/                      # SwiftUI 主应用（首页、媒体库、详情、全屏播放器、探索、管理）
└── scripts/
    └── build-ipa.sh             # 生成未签名 .ipa 脚本（供 SideStore / AltStore / TrollStore 自签）
```

## 本地构建与测试

### 环境要求
- macOS + Xcode（含 iOS SDK）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

### 运行协议层单元测试
```bash
cd Packages/OSMCore && swift test
```

### 生成 Xcode 工程并调试
```bash
xcodegen generate
open OSM.xcodeproj
```

### 打包未签名 `.ipa`（支持将缓存与产物输出至外置盘/NAS）
```bash
./scripts/build-ipa.sh

# 如本机空间有限，可指定外部目录存放 SPM 缓存、Archive 与 .ipa：
OSM_IOS_BUILD_ROOT=/path/to/external/osm-ios ./scripts/build-ipa.sh
```

## 第三方开源许可说明

详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
