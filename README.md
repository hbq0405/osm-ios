# OSM iOS / iPadOS

OneStop Media（OSM）原生 iOS / iPadOS 客户端，基于 **Swift 6 + SwiftUI** 构建，聚焦原生影音播放、多账号与多服务器管理以及一站式媒体库体验。

## 核心特性

### 1. 视频与音频播放（`OSMPlayer` / `AVPlayer`）
- **视频引擎 — AetherEngine（锁定 `7.84.0`）**：基于 FFmpeg 解复用与 Apple **VideoToolbox**（H.264 / HEVC Main10 / AV1，软件回退如 `dav1d`/libavcodec）构建，支持开启 HDR10 / HLG / Dolby Vision 渲染链路、蓝光 `.iso`（读取 OSM `BlurayPlaylist`），以及内封/外挂文本、PGS 图形字幕与 OSM 服务端 AI 实时字幕翻译。
  - **机型与真机边界说明**：实际硬解覆盖（如 AV1 硬解需 A17 Pro / M3 及以上芯片）、HDR / Dolby Vision 显示与空间音频 / Dolby Atmos 输出（取决于上游默认配置、解码链路及外接音频设备能力）均需以真机实测为准，不能以模拟器结果替代。
- **源站凭证隔离与 115 302 兼容**：
  - 视频首次请求按目标地址与已验证 OSM 服务端 origin 严格隔离：同源流携带认证头，外部 `.iso` 或第三方直链仅发送非敏感 `User-Agent`，不外发 `X-Emby-Token`。
  - 统一客户端 `User-Agent` 供 115 302 直链兼容；AetherEngine 在 302 跨源跳转时剥离鉴权头并保留 `User-Agent`。音乐播放使用系统 `AVPlayer`（独立于 Aether 管线，不支持的封装/编码自动回落服务端 FLAC 转码）。
- **OSM 专属播控能力**：
  - 片头 / 广告贴片 / 下集预告 / 片尾彩色进度区间与一键/自动跳过
  - 弹幕（DanmakuKit，锁定 `1.6.0`）：字号、透明度、密度、显示区域与速度可调，开关与服务端同步
  - ASS/SSA 特效字幕（libass，经 swift-ass-renderer `1.3.3`）：内嵌与外挂均按原始字体、颜色、位置和特效显示，内置思源黑体补缺字，可关闭
  - 字幕时间偏移与字号调节、长按 2× 倍速
  - 播放器内可选画质：自动 / 原画，或由服务器转码为 4K、1080p、720p 的指定码率（需服务器开启转码），适合在外网节省上行带宽；只对当前影片（或正在连播的剧集）生效，打开新片恢复自动
  - 横屏自动裁掉片源自带的上下黑边（按服务器预览图或正在播放的画面识别，转码时同样有效），可在播放器菜单关闭
  - 画中画（切后台自动进入，换集不关窗）、锁屏与控制中心控制、AirPlay 投屏
  - 播放详情：直接播放还是服务器转码、转码前后的码率与音视频格式，以及本机解码（如实区分硬解 / 软解）、缓冲、掉帧和网速
  - 分季「第 N 音轨序号锁定」（按账号与服务器分区持久化，与 `etkn-tv` 对齐）
  - 播放开始 / 进度心跳 / 停止上报（会话同步消费，避免重复或错配）

### 2. 原生视觉与双端自适应（`OSMDesignSystem`）
- **OSM 翡翠玻璃美学**：深石墨暗底 + OSM 翡翠松石绿强调色，主题色跟随账号偏好，支持 OLED 纯黑模式。
- **偏好设置多端同步**：默认音轨/字幕顺序、片头片尾处理、首页内容、卡片大小等保存在服务器账号上，与网页端共用一份。
- **iPhone**：4 + 1 悬浮玻璃胶囊底栏 + 右侧独立圆形全局搜索入口。
- **iPad**：原生 `NavigationSplitView` 侧栏工作台 + 自适应多列网格。
- **图片缓存 — Nuke（锁定 `13.0.6`）**：海报、剧照、照片与头像走独立磁盘缓存并按显示尺寸缩小解码；缓存键不含令牌与主机端口，按 `(服务器, 用户)` 隔离。

### 3. OSM 协议、安全与多账号隔离（`OSMCore`）
- **默认 HTTPS 与同源凭证策略**：登录页默认启用 HTTPS（仍可显式关闭以连接受信任局域网 HTTP，并附明文传输提示）；认证、常规 API、SSE 与浏览器会话签发统一禁止跨源/降级自动重定向。
- **清晰的会话持久化策略**：
  - **保持登录**（默认开启）：仅在系统 Keychain 加密保存 Access Token（**默认不保存原密码**），关闭后为临时会话，重启 App 不恢复。
  - **记住密码**（默认关闭）：仅在用户显式开启后将原密码加密存入本机 Keychain，用于令牌失效后的一键重登。
  - **不保存的账号**：私密账号，以及未在偏好设置中开启「保存管理员账号」（服务器端设置，与网页端共用）的管理员，不论登录时怎么选都不在本机保存令牌和密码，只保留账号，重新打开 App 或离开超过 1 分钟后，点账号输入密码即可登录；正在播放（画中画、音乐等）时不会退出。
- **多账号与动态端口**：
  - 账号切换先验证目标用户与服务器身份后再原子切换并重建视图树，失败时完整保留当前会话不串号；搜索历史、分季音轨锁、媒体库排序与跳过偏好均按 `(服务器, 用户)` 独立分区。
  - 支持 OSM **Cloudflare HTTPS 动态端口自动跟踪**与服务器身份校验（`direct.<host>` / `direct-<host>` / 同主机换端口），动态端点变更同步刷新 API、海报/照片与 SSE 推送。
  - 管理员后台 Web Bridge 使用非持久化隔离 `WKWebsiteDataStore` 与同源导航限制，签发失败直接报错，杜绝跨账号 Cookie 复用。

## 目录结构

```text
.
├── project.yml                  # XcodeGen 工程配置（运行目标 iOS 17.4+, iPhone + iPad）
├── Packages/
│   ├── OSMCore/                 # 纯 Swift 网络、协议模型、Keychain、SSE、路由与单元测试
│   ├── OSMDesignSystem/         # 翡翠玻璃主题色板、海报/续播/Bento 组件
│   └── OSMPlayer/               # AetherEngine 硬解后端、弹幕、字幕层、实时翻译与锁文件
├── OSMApp/                      # SwiftUI 主应用（首页、媒体库、音乐、照片、详情、播放器、管理）
├── scripts/
│   ├── build-ipa.sh             # 生成未签名 .ipa 脚本（供 SideStore / AltStore / TrollStore 自签）
│   └── check-release-version.sh # 发布前检查版本号是否比上次发布的新
└── .github/workflows/ci.yml     # 单元测试、打包与发布 CI（仅手动触发，平时在 Mac 上打包发布）
```

## 本地构建与测试

### 环境要求
- **编译工具链**：macOS + **Xcode 26.0+**（Swift 6.2+ 工具链，因 `swift-ass-renderer 1.3.3` 要求 `swift-tools-version: 6.2`；本仓库已通过 **Xcode 27.3** 与 **XcodeGen 2.49.1** 验证）
- **运行部署目标**：iOS / iPadOS **17.4+**（与编译所需 Xcode 版本独立）
- **工程生成工具**：[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- **ATS 说明**：为兼容自建局域网/公网 IP 的 HTTP 媒体服务与部分第三方直链，工程保留了 `NSAllowsArbitraryLoads`，由客户端协议层默认 HTTPS 与严格重定向校验保障登录与接口凭证安全。

### 运行协议层单元测试
```bash
cd Packages/OSMCore && swift test
```

### 生成 Xcode 工程并调试
```bash
xcodegen generate
mkdir -p OSM.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp Packages/OSMPlayer/Package.resolved OSM.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
open OSM.xcodeproj
```

### 打包未签名 `.ipa`（支持外部目录缓存，且永不删除用户自定义 DerivedData）
```bash
./scripts/build-ipa.sh

# 如本机空间有限，可指定外部目录存放 SPM 缓存、Archive 与 .ipa：
OSM_IOS_BUILD_ROOT=/path/to/external/osm-ios ./scripts/build-ipa.sh
```

### 发布版本
版本号只在 `project.yml` 的 `MARKETING_VERSION` 改一处，App 内「我的」页底部和发给服务器的客户端版本都取自这里。每次发布都必须用比上次更新的版本号，上次发布的版本以 GitHub 上最新的 `v*` 标签为准。

GitHub 的 macOS 机器经常排不到，所以在 Mac 上打包并上传，推送代码和标签不会触发 GitHub 编译。改好版本号后（以 `0.4.0` 为例）：
```bash
./scripts/check-release-version.sh && ./scripts/build-ipa.sh
# 提交并推送 main，再打标签
git tag v0.4.0 && git push origin v0.4.0
# 把上面生成的 IPA 改名为 OSM-0.4.0-unsigned.ipa 后上传
shasum -a 256 OSM-0.4.0-unsigned.ipa > SHA256SUMS.txt
gh release create v0.4.0 --verify-tag --title "OSM iOS v0.4.0" --generate-notes \
  OSM-0.4.0-unsigned.ipa SHA256SUMS.txt THIRD_PARTY_NOTICES.md
```

## 许可与第三方开源声明

本项目仓库尚未附加独立开源分发许可证前，默认保留全部权利（All Rights Reserved）；公开发布二进制或源码前请确认最终项目许可意图，并随分发产物提供第三方组件声明。

第三方依赖与许可证详情见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
