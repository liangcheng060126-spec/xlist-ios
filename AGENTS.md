# Xlist iOS 项目持久化规则

适用本独立苹果端项目（本地 `E:/GPT/xlist-ios`，GitHub `liangcheng060126-spec/xlist-ios`，默认分支 `main`；独立安卓发行项目在 `E:/GPT/xlist-refactored` / `liangcheng060126-spec/xlist-refactored`）。2026-12-28 Stage 0 已落地，原生 iOS 行为仍需云端与真机验收。详细设计见 [渐进适配大纲](docs/android-ios-adaptation.md)。

1. **架构契约（已实施）**：共享 Flutter/GetX UI、仓库与 Floor/Dio；差异以 platform_capabilities.yaml schema/revision 和 Dart 常量矩阵为契约，28 项能力、11 个 io.xlist/* 通道必须同步登记。遵守 UI 入口、服务注册、原生调用三层守卫，自有 Android 通道只能使用 CapabilityMethodChannel/CapabilityEventChannel。区分 hostPlatform、capabilityProfile、simulated；CAPABILITY_PROFILE 只允许 debug/profile/测试模拟，release 一律真实宿主。MediaCodec/VideoToolbox 按宿主选择，Android 模拟 iOS 不得向 Android 发 iOS 参数。

2. **工具链与避坑（已实施）**：固定本机 E:\GPT\tools\flutter\bin\flutter.bat（Flutter 3.24.5 / Dart 3.5.4），iOS target 12.0，CI 优先 Xcode 16.4。保留 pubspec.lock 和已核验 Podfile.lock：OrderedSet 6.0.3 / XIJKPlayer 0.7.18；禁止旧 DKImagePickerController、DKPhotoGallery、SwiftyGif 与 stdc++ 残留，验证真机 arm64 平台而非仅架构。不通过升级依赖或移除测试回避问题。受保护 vivo V2547DA 及本机 guarded-devices.local.txt 不得普通 flutter run/adb install；遵循用户 adb_usb_guard safe_install.py root 任务安装流程，掉线不得视作 root 丢失。

3. **本地预检与云构建（已实施配置；云端待验证）**：每轮运行 .\dev.cmd verify-ios、固定 Flutter test --no-pub、.\dev.cmd verify-playback、固定 Flutter analyze --no-pub，要求全部旧测试加新增测试通过、0 error、无新增 warning；既有 warning/info 要明确报告，不能隐藏或伪称 analyze 完全零问题。两套 iOS CI 共用 bash scripts/verify-ios-pods.sh（pod install --deployment、Manifest/lock、git diff、框架检查）并在 Flutter 构建后 --post-build，注入 APP_GIT_REVISION/APP_BUILD_CHANNEL。Codemagic release/* push+changeset，GitHub workflow_dispatch 手动备用。不能在阿里云运行服务器装构建工具或编译。当前交付不 git commit/push，复核后按明确授权统一提交。

4. **iPhone 自检与隐私（已实施；真机待验收）**：首帧后约 2 秒、仅前台自动轻量本地自检，手动共用同一 Future；单探针 1.2 秒、总预算约 5 秒，无网络/DNS/权限弹窗/插件重初始化。DownloadService 失败不阻断启动，核心失败提供无 GetX 的脱敏复制页面。RuntimeDiagnostics 内存有界、写入与清空串行，保存当前/上一会话；报告 Markdown+JSON 同模型、字段和枚举严格白名单，unknown/untested 不冒充成功。严禁报告包含 URL/IP/域名/凭据/Token/密码/文件视频目录名/原始异常消息堆栈/设备名/IDFV/账号服务器任务 ID；iOS 仅 systemVersion、格式校验 machine、isPhysicalDevice、设备类别。任何新增输出字段先加隐私负向测试；默认分享只发脱敏报告，iPad 必须 sharePositionOrigin，清空连同摘要和临时报告文件。

5. **渐进适配与验收（Stage 0 已实施，Stage 1～4 规划）**：Stage 1 核心媒体/音轨字幕与真实首帧，Stage 2 后台音频下载相册分享，Stage 3 文件缓存缩略图 PiP，Stage 4 VPN/LAN/光盘等高成本能力；不把已有插件或编译成功写成真机通过。每迭代闭环：更新映射→实现守卫/降级→固定词汇埋点→本机全量预检→复核后提交→云构建→iPhone/iPad 清单与脱敏报告→反馈映射。首帧/失败每播放尝试去重，取消/切换独立分类；播放比例告警至少 5 个有效尝试、缩略图比例至少 20 样本。优先保住 Android 行为、构建与既有 261 项测试。
