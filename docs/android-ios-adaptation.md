# Xlist Android→iOS 映射与渐进适配大纲

更新：2026-12-29。Revision 6 已在工作区实现，Swift 尚未通过 Xcode 16.4 编译与真机流畅度/后台验收。本文区分已实施的 Stage 0 基础设施与尚待云构建、真机验收的原生能力。Android 现有行为及回归测试是适配基线，不能以适配为由删除测试或跳过守卫。

## 架构契约

共享 Flutter/GetX 页面、仓库、Floor/SQLite、Dio 和设置存储；平台差异通过 `platform_capabilities.yaml`、`lib/common/platform_capabilities.dart` 及通道适配边界表达。能力决定入口和降级路径，真实宿主决定播放器原生参数。每个 Android 专有能力都有 UI 入口、服务注册、通道调用前三层防护。`CapabilityMethodChannel` / `CapabilityEventChannel` 是最后一道防护，所有 `io.xlist/*` 通道必须使用它们。

`hostPlatform` 表示 Flutter 宿主平台，`capabilityProfile` 表示生效的能力集合，`simulated` 表示二者是否不同。`CAPABILITY_PROFILE=auto|android|ios` 只在 debug/profile/测试构建中生效；release 无条件按真实宿主选择。测试中的 Flutter 平台覆盖仅用于验证守卫。Android 上模拟 iOS 用于检查功能隐藏和降级，不代表已验证 iOS 插件或沙盒行为。MediaCodec/VideoToolbox 始终按宿主选择，不能按模拟 profile 选择。

### 能力映射表

根目录 YAML 的 `schema_version: 1` 与 `revision: 6` 是当前契约；28 行能力逐项登记 Android/iOS 策略、Stage、通道归属、实现、降级、验证和运行期信号。每行采用标准 YAML 支持的内联 JSON mapping，便于无额外 Python 依赖校验。Dart 常量矩阵必须逐项一致；增加能力或通道必须同时修改映射、实现、验证脚本和测试。`shared` 为共享实现，`native` 为插件/宿主实现，`fallback` 为显式降级，`disabled` 为暂不开放。

| 应用通道 | 能力 | iOS Revision 6 策略 |
| --- | --- | --- |
| `io.xlist/cache_storage` | cacheStorage | disabled：应用沙盒缓存 |
| `io.xlist/video_thumbnail` | videoThumbnails | native：本机 `image-v1` → 独立服务器缩略图 → 可选私网 NAS → 原生 `AVAssetImageGenerator` / `ephemeral URLSession + ImageIO` 轻量化下采样（约 40 KiB），可取消可视区重调度与 48 MiB/300 文件磁盘 LRU |
| `io.xlist/reader_display` | readerDisplay | fallback：Flutter 阅读布局 |
| `io.xlist/proxy` / `io.xlist/proxy_events` | proxy | disabled：直接连接 |
| `io.xlist/disc_media` | discMedia | disabled：普通媒体可用，拒绝 ISO |
| `io.xlist/picture_in_picture` | pictureInPicture | native：AList/OpenList MP4/MOV/M4V（含自定义鉴权头）与无头 HLS 优先 AVPlayerLayer；MKV/FLV/带头 HLS 使用 iOS 15+ SampleBuffer 独立 420v NV12 + BT.709 池、专用显示层宿主、先校时后投帧、真显示就绪门禁；对称单次双向回退、显示输出回读与脱敏路由/显示/时钟诊断；iOS 12–14 按媒体支持性使用 AVPlayerLayer / 普通播放 |
| `io.xlist/local_files` | localFiles | native：两个沙盒子目录、选择器授权目录与只读检查器 |
| `io.xlist/diagnostics` | processDiagnostics | fallback：共享运行期摘要 |
| `io.xlist/lan_share` | lanShare | disabled：系统分享 |
| `io.xlist/server_backup` | serverBackup | fallback：临时配置文件和系统分享 |

## 工具链基线与构建约束

- 本机 Flutter 固定 `E:\GPT\tools\flutter\bin\flutter.bat`，Flutter **3.24.5**、Dart **3.5.4**。不升级 Flutter、插件或 lockfile 来回避验证失败。
- iOS deployment target **12.0**；CI 优先 Xcode **16.4**；GitHub 手动 runner 保留选择，缺少 16.4 时必须验证实际 Xcode ≥16。CocoaPods 锁文件记录版本 **1.17.0**。
- 已回收验证过的 Podfile.lock，原始 SHA-256 为 `74fcf740d6ec2c90f0a3c22f5940d820f979431a5f09c8b776518937351b21bd`。固定 OrderedSet **6.0.3**、XIJKPlayer **0.7.18**；禁止 DKImagePickerController、DKPhotoGallery、SwiftyGif。
- 两套 iOS CI 共享 `bash scripts/verify-ios-pods.sh`：`pod install --deployment`，Manifest/lock 对比，Git diff，移除 stdc++ 残留，并检查实际 arm64 二进制的 iPhoneOS 平台 load commands。不能以存在 arm64 架构代替真机平台验证，arm64 模拟器也存在。
- Flutter 构建后必须调用 `bash scripts/verify-ios-pods.sh --post-build`，防止 Podfile、Podfile.lock、pubspec.lock 被静默重写。构建注入短 Git revision 与 `codemagic|github-actions` 来源。
- Codemagic 自动响应 `main` 与 `release/*` push，按明确 changeset 过滤并取消旧构建；GitHub `workflow_dispatch` 是手动备用。本仓库（`xlist-ios`）专用于苹果端开发与云端编译（保留 `android/` 供 Windows+Android 模拟调试），纯安卓发行版独立维护于 `xlist-refactored`。Stage 0 只配置流水线，本机通过不能替代云端产物检查。
- 不在阿里云运行服务器安装构建工具或编译；保留服务、运行依赖、账号数据和回滚产物。

## Stage 0～4 路线图

| 阶段 | 已实施或规划 | 验收出口 |
| --- | --- | --- |
| Stage 0 映射与可观测性 | 已实施：28 项矩阵、11 通道登记、严格 CI、本地预检、初始化状态、白名单自检报告及设置页入口 | 本地测试通过；云端严格安装和 iPhone 自检待实际运行 |
| Stage 1 核心媒体 | 规划验收/补适配：远程浏览登录、普通视频/音频、硬解/软解、音轨、字幕、图片与漫画 | 真机真实首帧、切换/重试无串台、iPad 布局；不能只看 prepared/started |
| Stage 2 系统服务 | 规划验收/补适配：后台音频、通知控制、下载、相册、系统分享与文件选择 | 前后台/锁屏、下载回调、拒绝权限和取消分享均有明确结果 |
| Stage 3 平台文件与显示 | 规划：iOS 缩略图生成、文件访问授权、缓存管理、PiP 和原生阅读体验 | 平台授权、沙盒和生命周期适配，按能力逐项开放 |
| Stage 4 高成本平台能力 | 规划：代理/VPN、LAN 服务、光盘媒体替代方案 | 先评估系统限制、entitlement 与实现成本，再做独立设计；默认保持 disabled |

插件已存在或 iOS 代码能编译不等于能力验收通过；每项迁移按 native/fallback/disabled 明确表达。

## 初始化与自检

`DeviceInfoService`：notStarted → initializing → ready/failed；仅公开标准失败分类及 iOS 安全摘要。`PlayerNotificationService`：区分 uninitialized/nativeAudioService/dartFallback/failed，分别记录 notification.init.native/fallback。`DownloadService` 分插件、端口、回调三个阶段记录状态；失败关闭端口并保留服务对象，Global.init 继续启动，下载入口显示不可用。核心数据库等必要步骤失败时运行无 GetX 依赖的最小启动失败页面，可复制标准分类摘要。

首帧后约 2 秒，仅在前台自动执行一次本地自检；自动与手动共用进行中的 Future。每探针约 1.2 秒超时，总预算 5 秒，探针并行进行有限本地 I/O。自检不进行网络请求、DNS、权限申请或插件重新初始化，切入后台不发布新结果。

14 项探针：app.build、platform.identity、capabilities.snapshot、storage.support/documents/temporary、diagnostics.storage、database.ready、device_info.ready、audio_service.mode、download.init、servers.summary、session.previous/current。存储探针用随机微型文件写/读/删；数据库检查只读 `SELECT 1`，服务器摘要仅执行 `SELECT url FROM server` 后在内存分类。没有把路径或查询结果原文交给报告。

## 自检报告 Schema 与隐私契约

Schema v1 的根字段：`schema_version`、`checkedAt`、`probes`、`current`、`previous`、`samples`、`adapters`、`findings`。每项探针包含固定 status 和白名单 data。Markdown 与尾部 JSON 由同一个已过滤模型生成；未知为 `unknown`，无样本/缺项为 `untested`。报告仅手动复制或分享，无自动上传。

**禁止输出**：URL、裸 IP、域名、凭据、Token、密码、文件/视频/目录名、原始异常消息或堆栈、设备名、IDFV、账号 ID、服务器 ID、任务 ID。异常只能输出 `missing_plugin|platform_exception|timeout|unexpected`；不调用异常 toString 后交给报告。详细本地 DiagnosticLog 与报告分离，分享默认只分享脱敏报告。

iOS 设备仅允许经格式校验的 systemVersion、utsname.machine、isPhysicalDevice 与 iPhone/iPad/unknown 类别。构建版本、build、Git revision 按独立格式校验，构建来源采用固定枚举。服务器仅允许协议 `http|https|invalid|other`、端口整数、地址类型 `private|public|loopback|linkLocal|hostname|invalid|other`、hasBasePath 和计数；不使用 DNS，IPv4 映射 IPv6 也需正确分类。

运行聚合器与 DiagnosticLog 单向隔离，最多 32 组错误、64 条最近事件；缩略图去重键和播放尝试仅留内存且有界。会话摘要为 diagnostics/session-summary.json，临时文件写入后替换，保存当前与上一会话。清空先推进 generation，串行等待写入/自检完成，清除摘要与临时报告，防止旧异步任务复活。新的业务活动仍会重新记录。

确定性 findings：P0 核心启动/数据库失败，P1 存储失败、播放有效尝试 ≥5 且失败率 ≥20%，P2 通知 Dart 回退/下载未就绪，P3 缩略图样本 ≥20 且可解析率 <50%；unknown/untested 生成待验证项。取消和被替换播放不计为失败。prepared、started 和真实 videoRenderStart/audioRenderStart 首帧各自计数，不混为“播放成功”。

## 每次迭代闭环

1. 更新映射与 Stage，先定义当前平台策略和降级。
2. 在 UI、注册和通道边界实现守卫；播放器宿主参数独立判断。
3. 只加固定词汇埋点，新增报告字段先写隐私负向测试。
4. 运行 `.\dev.cmd verify-ios`：校验 SDK、强制 lock、静态配置、analyze 0 error、全量测试，以及 CAPABILITY_PROFILE=ios 零 Android 通道调用。
5. 运行固定 Flutter 的 `test --no-pub`、`.\dev.cmd verify-playback` 和 `analyze --no-pub`。仓库原有 warning/info 明示保留，禁止新增 warning；verify-ios 用 no-fatal-infos/no-fatal-warnings 只放行已有非 error 项，不能隐藏输出。
6. 复核工作区后再统一提交/推送；云端验证严格依赖、arm64 真机产物和校验和，再执行真机清单，把报告 findings 对应回映射。

开发命令：`.\dev.cmd run -Device <serial> -CapabilityProfile ios` 用于未受保护 Android 设备 debug 模拟；release APK 即便传入该 define 也始终使用宿主策略。受保护 vivo V2547DA/本机 guarded-devices.local.txt 禁止普通 flutter run 安装，使用用户指定 adb_usb_guard safe_install.py；断线不代表失去 root，不得改走普通安装。

## iPhone / iPad 真机验收清单

- 首次启动、无服务器/已有服务器、数据库迁移正常；下载/通知插件异常时仍可打开诊断页，核心失败可复制脱敏摘要。
- 前台首帧后产生一轮自检，离线、无权限情况下没有网络/DNS/弹窗；重复点击重新检查复用 Future。
- HTTP/HTTPS、私网/公网/hostname/basePath 服务器只显示类别；报告全篇核对不存在地址、账号或内容名。
- 视频/音频首帧真实产生，硬解和软解切换可恢复；切集、取消、退出和重试统计不串台；音轨选择等待原生完成，字幕加载与选择正常。
- 前后台、锁屏、其他应用抢音频焦点及恢复；通知原生模式不能被 Dart 回退冒充。
- 下载初始化、端口、回调状态明确；下载失败不挡浏览；暂停、恢复、完成、删除及系统打开正常。
- 保存图片的同意/拒绝结果；iPhone 分享成功/取消/不可用；iPad 分享锚点有效。
- 主按钮运行并复制 Markdown+JSON，导出独立 Xlist-SelfCheck-version-build.md；详细日志只能本地预览。
- 清空时与正在运行的自检/写入竞争，确认旧摘要与报告不复活；杀进程重启可读上一会话脱敏统计。
- Android 专有入口隐藏，不出现 MissingPluginException；Android 实机与全部旧回归测试继续通过。

信号命名：platform_capabilities.yaml 的 signals 使用点分显示名，报告 RuntimeEvent / ProbeId 使用下划线 wire 名；将点替换为下划线即可对应（playback.first_frame → playback_first_frame）。fs_list / auth_login 是 http_complete.data.api 的 API 分类，不是独立事件。服务器聚合最多 31 个分类，溢出汇总为 scheme/address=other，仅保留 count。samples 包含 playback/thumbnail 的 count 和 available/untested 状态。

## Revision 2 原生边界与降级

28 项能力、11 个唯一通道保持不变。只有 videoThumbnails / pictureInPicture / localFiles 在 iOS 升为 native；MethodChannel 通过 supportsPlatformChannel 开放三项，EventChannel 仍只允许 Android。Android 宿主模拟 iOS、iOS 宿主模拟 Android、Web 和其他宿主都不能调用错平台通道。supportsAndroidNativeFeatures 保持只表示 Android 原生功能，不开放代理、光盘、LAN 或 Android cache_storage。

缩略图和 PiP 共用 MediaAssetFactory。公共/签名直链原样创建 AVURLAsset；默认 User-Agent/Accept-Language 不触发自定义加载器。额外鉴权头使用 AVAssetResourceLoaderDelegate + URLSession，每次最多 256 KiB，校验 Range / 206 Content-Range、currentOffset、总长度和 UTI，跨源跳转只保留传输默认头。忽略 Range 的大响应立即取消。需要鉴权的 HLS 明确返回 AUTH_HLS_UNSUPPORTED。禁用 AVURLAssetHTTPHeaderFieldsKey，因为它不是 Apple 公开支持的 HTTP 请求头接口。

缩略图 key 为严格 SHA-256 格式，480×480 上限、JPEG 0.78、最多两个在途任务，12 秒超时，约 1 秒取帧并回退 0 秒。损坏缓存重建，账号身份包含 serverId / userId / serverUrl / token，只在内存中使用摘要，绝不进入报告。列表遵循服务器图 → 备选图 → 原生抽帧 → 图标；播放器封面保留已解码成功的服务器图。关闭预览停止本地缩略图请求和采样。

PiP 交接经过 preparing / starting / active / restoring；AVPlayer 的可见宿主放在 Flutter 播放区域，iOS rect 为 UIKit points，Android 继续使用物理像素。进入前暂停 Fijk，交接锁覆盖通知栏控制、切集、解码器切换和旧位置流。只有系统 didStart 才报告 active；restore 使用最新原生位置和播放状态，closed 保存进度并暂停，后台退出则等回到前台恢复。旧路由/sourceGeneration 回调失效，退出页面释放 KVO、通知、定时器、播放器与目录授权。

本地文件根仅为 Documents/Files（我的文件）、Documents/Downloads（下载）及用户显式选择的目录。不能浏览整个 Documents，不能访问其他 App 私有目录。外部授权使用 minimalBookmark，书签保存在 Application Support/xlist_local_roots.json，访问通过引用计数持有 security scope；读写使用 NSFileCoordinator。路径为 rootId+相对路径编码 URI，拒绝 ..、恶意符号链接和内置根目录删除/重命名。复制/移动默认拒绝覆盖，先写临时文件，逐块验证成功再提交，移动最后删除源。iOS 12 选择文件后复制导入 Files；iOS 13 起可授权目录。iPad 分享设置 popover 来源。

本轮不启用 UIFileSharingEnabled / LSSupportsOpeningDocumentsInPlace：GetStorage 的 .gs / .bak 默认在 Documents 中，可能包含服务器凭据，直接开放整个目录会泄漏。未来只有先迁移敏感存储并做兼容回收，才能重新评估。文件管理和检查器采用 clean-room 实现，仅参考功能要求，不复制 WQ Files 或其他 GPL-3.0 源码；不含越狱/沙盒逃逸/私有 API。

只读检查器按需读取：readRange 单次最多 64 KiB；文本首次最多 256 KiB，支持 BOM/UTF-8 边界和 Latin1 回退；Hex 每页 4 KiB、每行 16 字节；Plist 最大 2 MiB、16 层/2000 节点并限制字符串和 Data；SQLite 用 READONLY、query_only、兼容时 trusted_schema=OFF，只列普通表并验证表名，拒绝任意 SQL，每页最多 50 行/64 列，限制单元格、总响应和执行时间，WAL 无法安全打开时提示先由原应用关闭。

新增探针 thumbnail_adapter / pip_support / local_files_adapter，仅检查适配器、缓存目录或硬件支持；单探针 1.2 秒/总体 5 秒，不联网、不解码、不弹窗、不扫描外部目录、不真正启动 PiP，模拟模式零原生调用。新增事件 thumbnail_cache_hit / thumbnail_generate_attempt / thumbnail_generated / thumbnail_unsupported / thumbnail_failed / thumbnail_cancelled；pip_attempt / pip_started / pip_restored / pip_closed / pip_failed / pip_unsupported；local_root_added / local_root_removed / local_access_failed / local_list_loaded / local_mkdir / local_rename / local_copy / local_move / local_delete / local_share；inspector_text / inspector_hex / inspector_plist / inspector_sqlite。adapters 概要只含这些固定事件名和整数。书签、文件内容/路径、SQL 表名/字段值、PiP id、缓存摘要、媒体 headers 都不进入报告、导出或持久化诊断。

## Revision 2 首轮 Xcode / iPhone / iPad 验收

- Xcode 16.4 严格 deployment Pods 构建：Swift 5 / target 12.0、所有五个 Swift sources 和 libsqlite3.tbd 链接、arm64 iPhoneOS、无锁文件变化。
- 三项轻探针离线运行无弹窗/解码/网络；报告 JSON、Markdown、摘要持久化和重启历史核验没有敏感样本。
- 缩略图：短视频/旋转视频/0 秒回退、公共及百分号签名 URL、Authorization/Referer/Cookie、正确/错误 Range、跨源跳转、忽略 Range 大响应、鉴权 HLS/MKV、损坏缓存、断网/超时/取消、滚动并发、关闭预览、账号切换。
- iPhone/iPad PiP：支持性、可见宿主、播放/暂停状态与进度、纯音频/MKV/HLS 降级、准备超时、锁屏/前后台、系统恢复/关闭、后台关闭后前台恢复、通知栏拦截、无双声、退出/旧回调、宿主旋转和 iPad 分屏。
- 文件：两个内置根、目录授权/取消/过期/重启、iOS 12 导入提示、路径穿越/符号链接拒绝、引用计数、媒体切集/退出释放、冲突不覆盖、跨根复制移动验证、删除确认、排序和多选逐项结果、iPad 分享与预览结束释放。
- 检查器：UTF-8 截断/BOM/Latin1、超大文本/Hex 分页、XML/binary Plist/深层/大 Data 截断、SQLite 表名引号/分页/大单元格/损坏库/WAL/执行超时，均无编辑和原始 SQL 入口。

本机静态检查不能证明 Swift 能编译或原生交互正确；上述项目必须在云端 Xcode 构建和 iPhone/iPad 真机分别记录结果。

## Revision 3 原生增强与低存储优化

28 项能力与 11 个唯一通道不变，契约升级至 `revision: 3`；不改 `pubspec.lock`、`ios/Podfile`、`ios/Podfile.lock`。

- **通用多格式与在线挂载地址系统小窗（iOS 15+ SampleBuffer + iOS 12–14 AVPlayerLayer 双引擎）**：本地 `packages/fijkplayer`（`FijkPlugin.h/.m`、`FijkPlayer.h/.m`）提供线程安全单槽位 `CVPixelBuffer` 订阅、暂停快照、旋转角与直接播放/暂停/seek 控制；`PictureInPictureBridge.swift` 在 iOS 15+ 优先走 `AVSampleBufferDisplayLayer` + `AVPictureInPictureController.ContentSource`（iOS 17+ 优先 `sampleBufferRenderer`），直接复用 `fijkplayer` 正在播放的解码器、音频与在线挂载鉴权/重定向连接，覆盖 MKV/AVI/FLV/WebM/TS 及 OpenList/WebDAV/网盘流；帧桥接不可用时完整清理后最多回退一次到 `AVPlayerLayer`。SampleBuffer 路径下不暂停 Fijk、`nativeOwnsPlayback == false`、`keepPlaying == true`。
- **图片浏览长按快捷分享**：连续条漫与单页模式均稳定触发长按菜单；远程图片提供「快捷分享 / 保存到相册 / 复制链接」，优先复用磁盘缓存原图并自动清理临时文件，iPad 在下载完成后重算 `sharePositionOrigin`，上下文变化或越界时退回当前可见区域中点的 1×1pt 锚点；iOS 本地图片提供「快捷分享 / 保存到相册 / 使用其他应用打开」，原生保存与分享严格持有并在 `finally` 释放 security-scoped lease；Android 本地图片长按保持原 URI 的系统打开流程。
- **NAS 缩略图写回与手机轻量化缓存**：iOS 开放局域网 `.xlist-thumbnails/` 读写开关（默认关闭，连接层解析结果必须全为私网地址，原文件与缩略图目录/读取条目的真实 provider 均须为 Local，关闭重定向；视频 `frame-v1` 与打开图片后按需生成的 `image-v1` 独立命名，最长边 480px JPEG ≤512 KiB，受限尺寸真实解码、原子重命名、损坏/目录失败退避，不触发 Android `cache_storage`）。清缓存推进 generation、取消在途 NAS 下载并等待旧发布退出；原图租约仅覆盖本地小 JPEG 生成，释放后串行裁剪，再由独立小图写回。iOS 本地缩略图缓存增加 **48 MiB / 300 文件** 串行磁盘 LRU 淘汰，iOS 全局图片内存预算收敛至 64 MiB / 200 项，阅读器收敛至 6 页 / 并发 2，设置页新增「清理手机缩略图与图片缓存」。
- **视频播放器触控大按键**：按 Apple HIG（核心按钮 ≥48×48pt、居中大播放键 72×72pt、进度条 48pt 触控高度、可滚动倍速菜单、响应式 `LayoutBuilder` 布局）全面放大触控热区，覆盖 320～1024pt 宽度与文字放大零溢出。

## Revision 4 性能、大目录缩略图与诊断增强

28 项能力与 11 个唯一通道不变，契约升级至 `revision: 4`；继续冻结 `pubspec.lock`、`ios/Podfile`、`ios/Podfile.lock`。

- **SampleBuffer 小窗流畅度、快启与后台稳定**：
  - 帧投递切换为每订阅独立的 `.userInitiated` 串行队列（最多 1 执行 + 1 待处理最新帧）；iOS 17+ 直接向 `sampleBufferRenderer` 投递，iOS 15–16 在工作队列构造 `CMSampleBuffer` 后上主线程入队。
  - 建立 `direct`（零拷贝）→ `copy`（同格式 IOSurface 池逐行/逐平面复制）→ `rotate`（`Accelerate/vImage` 先缩后旋，初始长边 864px）→ `ciFallback` 四层可诊断像素路径。
  - 取消 iOS 进入前冗余 `update` 往返，布局等待收窄至 80ms，共享 10s 单次启动总预算；AVPlayer 播放交接使用 ±250ms 容差定位。
  - 渲染器 flush 恢复统一去重调度（100/250/500ms 退避），拆分真实来源帧 / 入队帧 / 重放快照监控，补齐 `#available(iOS 14.2, *)` 自动启动与 `willStartPictureInPicture` 衔接；同一兼容源连续两次 SampleBuffer 渲染故障后下一次点击优先 AVPlayer。
- **全尺寸图片轻量化缩略图与大目录不丢图调度**：
  - 移除 iOS 图片 10 MiB 截断，并将本机图片缩略图生成能力与默认关闭的 NAS 开关解耦；iOS 列表/网格禁止把原图 URL 交给 `CachedNetworkImage` 落入 `libCachedImageData`。
  - `VideoThumbnailBridge.swift` 扩展 `generateImage` 同时支持互斥的 `path` 与 `url + headers`（`URLSessionConfiguration.ephemeral` 临时下载 + 100 MiB / 15s 空闲 / 30s 总预算 + 跨源重定向头剥离 + ImageIO 480px/384px 下采样至 ~40 KiB、上限 128 KiB JPEG + 立即清理临时原图）；`touch` 按键节流避免命中时反复全盘扫描。
  - 移除列表/网格永久 `wantKeepAlive`，引入可取消、容量释放后自动唤醒的可视区消费者调度，彻底解决大目录超过 24 项后永久占位。
- **PiP 白名单固定枚举诊断**：
  - 仅对 `pip_started` 与 `pip_failed` 开放事件级固定枚举白名单（`engine`、`framePath`、`reason`、`phase`、`appState`、`elapsed`、`fallbackReason`），运行期、历史导入和报告输出三重校验，并在 64 条事件环中保护最近 8 条 PiP 关键事件不被大量缩略图事件挤出。

## Revision 6：AList 原生路由、隔离 NV12 与输出回读诊断

28 项能力与 11 个唯一通道保持不变，当前契约升级至 `revision: 6`，Dart `capabilityRevision = 6`。原生实现仍需 Xcode 16.4 编译、iPhone/iPad 真机验收；静态检查和模拟通道测试不代表真实显示或后台播放通过。

- AList/OpenList 原生优先：URL 必须非空、`Uri.tryParse` 成功且 scheme 为 `http|https|file|xlist-local`。`mp4|mov|m4v`（忽略大小写）无论是否携带 Authorization、Referer 或自定义 User-Agent，均先走 `AVPlayerLayer`；`m3u8` 仅在无自定义头时走原生，有头 HLS 仍走 SampleBuffer，因为 `MediaAssetFactory` 不接受鉴权 HLS。MKV/FLV/AVI/WebM/TS 和其他或未知容器优先 SampleBuffer。`DriverHelper.nativeHeaders` 继续剥离默认头，兼容容器的自定义头由原生资产工厂处理。
- `containerHintFor(url:, fileName:)` 先提取 URL path 最后一个路径分量的扩展名，仅在其为空时回退 `object.value.name ?? currentName.value`。扩展名归一化为 `mp4|m4v|mov|m3u8|mkv|flv|avi|webm|ts|other|unknown`；URL 已有非空未知扩展名时保留 `other`，不覆盖为文件名提示。原生 `enter` 仅新增该固定枚举 `containerHint`，不传原始文件名；query、fragment 不参与容器判断，签名 URL 保持原样供播放使用，绝不写入诊断。
- 原生启动拒绝 AVPlayer 并单次回退后，同源下次直接 SampleBuffer；URL、headers、playerId、source generation、本地授权或容器提示变化重置记忆。连续两次且原生明确可兼容的 SampleBuffer 渲染故障仍可让下一次先走 AVPlayer。无 SampleBuffer 能力或无 playerId 时走 AVPlayer。
- 每次进入共用 10 秒启动预算，最多切换引擎一次。首次 AVPlayer 且有 SampleBuffer 能力与有效 playerId 时 `canFallbackToSample: true`；任何回退后的请求均为 false。`PIP_USE_AVPLAYER` 到达时原生已释放 SampleBuffer，Dart 取当前播放位置和意图、暂停 Fijk 后交给 AVPlayer；`PIP_USE_SAMPLEBUFFER` 只接受 AVPlayer 尚未 started 的匹配请求，原生先完成 AVPlayer `cleanup()`，Dart 再按原意图恢复 Fijk 后请求 SampleBuffer。paused 源保持暂停。id/sourceGeneration/attempt/engine 拒绝陈旧回调，避免重复切换与双音频。
- SampleBuffer 使用独立隔离的 `420v` NV12 + BT.709 缓冲池：PiP 所持有的像素缓冲不复用解码器/Flutter 纹理输出缓冲，帧路径记为 `nv12`。采用专用 `AVSampleBufferDisplayLayer` 宿主，先确认宿主已附着且 bounds 有效，再以当前媒体位置校准时钟并确认成功后开闸投帧。首帧或截图入队不等于已显示，必须通过 `isReadyForDisplay` 门禁后才继续 PiP 启动；iOS 17.4 的 `AVSampleBufferDisplayLayerReadyForDisplayDidChangeNotification` 与 `.loadVideoPerformanceMetrics` 均要求就近 availability 守卫，旧系统保留兼容观察路径。
- 持续观察媒体位置、时钟推进、有效速率、漂移、renderer 状态、flush 需求以及源帧/入队/显示变化，恢复操作去重且有界。显示准备超时、显示停滞和时钟停滞分别归为 `display_timeout` / `display_stalled` / `clock_stalled`，恢复应用内播放并显示固定提示，不输出原始系统异常。
- 输出诊断区分源缓冲采样与真正显示缓冲回读：iOS 17.4+ 在就近 availability 守卫内调用 `displayedPixelBuffer()`，仅记录是否取得显示缓冲、亮度档位与格式枚举，不导出像素、图像或数值。`preventsCapture` 读取要求 iOS 13.0+，`isOutputObscuredDueToInsufficientExternalProtection` 要求 iOS 14.5+；旧系统使用 `unavailable|unknown` 等适用枚举，不能据此宣称画面已显示或无保护遮挡。`displayedBuffer` 也允许 `rateNonZero` 分类，但速率非零不代替实际视觉验收。
- Revision 6 为 `pip_started|pip_failed|pip_display_ready|pip_health|pip_recovery|pip_end` 统一增加四项路由诊断：`initialEngine` 固定为本次 `enter()` 首选引擎（`avPlayer|sampleBuffer`），即使回退也不改变；`routeReason` 固定为 `native_mp4|native_hls|auth_hls|non_native_container|av_rejected|sample_failures|no_sample_engine|unknown`；`hasNativeHeaders` 仅 `yes|no|unknown`；`containerHint` 仅上述容器枚举。实际引擎仍由 `engine` 表达，回退的固定失败原因由 `fallbackReason` 表达，原生回调不能覆盖 Dart 保存的首次路由。
- 另外六项固定枚举输出字段为 `displayedBuffer: yes|no|rateNonZero|unavailable|unknown`、`displayedLuma: nearBlack|nonBlack|unavailable|unknown`、`displayedFormat: bgra|420v|420f|x420|xf20|other|unavailable|unknown`、`preventsCapture: yes|no|unknown`、`outputObscured: yes|no|unavailable|unknown`、`pipRenderSize: zero|small|medium|large|unknown`。`framePath` 增加 `nv12`，仍兼容 `direct|copy|rotate|ciFallback|avPlayer|unknown`。
- 继续支持 `pip_display_ready`、`pip_health`、`pip_recovery`、`pip_end`。`diagnostic` 回调仅接受前三个事件，必须带完整匹配的 id/sourceGeneration/attempt/engine；字段放在 `diagnostics` map。closed/restore/completed 若带 diagnostics，额外记录 pip_end，不改变原有 pip_closed/pip_restored/pip_unsupported/pip_failed 计数或完成行为。reason 按事件校验，fallbackReason 对两种引擎均按固定失败原因校验。
- 显示/时钟诊断仅保留固定枚举：renderer、framePath、pixelFormat、surface、firstFrameKind、clockAnchored、firstPts、positionState、clockState、effectiveRate、clockDrift、clockSetResult、displayReady、rendererStatus、requiresFlush、sourceDelta、enqueueDelta、snapshotDelta、perfDisplayed、perfDropped、dropReason、playbackState、appState、textureSuppressed、hostReady、alphaState、lumaState、recoveryCount、phase、elapsed、checkpoint。原始 PTS、播放位置、速率数值、像素值、计数、URL、IP、路径、Token、headers、异常文本和未知键全部丢弃。`pip_attempt|pip_closed|pip_restored|pip_unsupported`、`local_*`、`inspector_*`、`thumbnail_*` 的事件 data 继续为空。写入、历史导入、JSON/Markdown 与文件导出使用相同白名单；Rev 4 / Rev 5 报告的旧计数键和合法枚举继续兼容，不要求补齐 Revision 6 字段。
- 64 条事件环保护 `pip_started|pip_failed|pip_display_ready|pip_health|pip_recovery|pip_end`，独立最多 16 条；超出 16 条先移除最旧 PiP 摘要，环满时优先移除其他事件，始终保留原有时间顺序。大量缩略图事件不会挤掉这些摘要；聚合计数仍保留总次数。

### Revision 6 真机验收

1. 分别准备普通及同源 AList/OpenList 鉴权 MP4/MOV/M4V、无鉴权 HLS、带头 HLS 与 MKV/FLV。补测无扩展名 CDN URL 搭配 MP4/MKV 文件名；从中段进入，MP4/MOV/M4V（包括 Authorization/Referer/自定义 User-Agent）及无头 HLS 应先走 AVPlayer，MKV/FLV/带头 HLS 应先走 SampleBuffer。核对四个路由字段，不把传入文件名写入报告。
2. 前台进入小窗并观察画面实际显示，检查首帧位置接近进入前进度；不得黑窗、闪旧截图或从零重新播放。核对 pip_display_ready 与启动诊断，不以收到 started 回调替代视觉验收。
3. iOS 17.4+ 核对 `displayedBuffer|displayedLuma|displayedFormat` 输出回读与 `pipRenderSize|preventsCapture|outputObscured` 桶值，SampleBuffer 期望 `framePath: nv12`；异常的 unavailable/unknown/nearBlack 必须结合实际画面判断。切回桌面持续至少 15 秒，确认画面与进度持续前进，声音只有一路；核对 bg_1s/bg_3s/bg_8s 健康检查中的时钟、显示、源帧和入队分类，不应持续 stalled/degraded。
4. 在小窗内暂停、恢复、快进和快退，然后回应用，确认音画与进度一致、暂停意图保留。关闭小窗应暂停；完成播放应按既有播放列表策略处理。
5. 对同一视频重复进入与回应用，验证无重复控制、无双音频、无旧 attempt 覆盖新会话；从 AVPlayer 启动拒绝回退的同源应直接复用 SampleBuffer 优先策略。更换视频或鉴权后应重新判断路由。
6. 对鉴权 MP4 触发 `PIP_USE_SAMPLEBUFFER`，核对仅两次 enter、回退后 `engine: sampleBuffer` 但 `initialEngine: avPlayer` 与 `routeReason: native_mp4` 保留，且 `fallbackReason` 有固定失败枚举。继续在可控失败下核对最多单次双向回退、显示超时/停滞及校时失败的固定提示与恢复路径；不能回退时必须记录 pip_failed，不能把失败算作成功或吞掉用户提示。
7. iPhone/iPad 分别导出脱敏 JSON/Markdown，检查新事件、pip_end 和旧计数；确认不存在 URL/IP/路径/Token/原始数字/异常文本。验收记录仅写系统版本、机型类别和固定枚举诊断，真实流畅度、后台与云构建结果按实际填写。
