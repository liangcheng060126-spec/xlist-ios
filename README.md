# Xlist 重构版

**在 Android 上管理 AList 和本地文件，把正在看的影片分享给同一 Wi-Fi 下的浏览器。**

你可以在手机上直接播放 NAS 里的 DVD ISO，也可以长按一季剧集的文件夹，生成二维码让平板接着看。接收设备只需浏览器。文件按需读取，手机无需先把整个文件夹打包。

**1.11.7 · Android 7.0+ · Flutter 3.24.5 · GPL-3.0**

[使用指南](README_zh.md) · [更新记录](CHANGELOG.md) · [从源码构建](#从源码构建) · [上游项目](https://github.com/xlist-io/xlist)

<p align="center">
  <img src="docs/screenshots/library.png" width="30%" alt="文件管理首页，含收藏夹、本地文件和服务器上的 DVD 镜像">
  <img src="docs/screenshots/playback.png" width="30%" alt="正在播放时长 16 秒的 DVD ISO 测试片">
  <img src="docs/screenshots/resume.png" width="30%" alt="从后台返回后，轻点继续播放">
</p>

<p align="center">文件管理 · DVD 主影片播放 · 前台恢复<br>截图来自 Android 实机，片源为自制测试图。</p>

## 从哪里开始

- **连接 AList**　首页点「新建」，填写服务器地址，测试通过后保存。可添加多个账号，通过底部「服务器」切换。服务器管理支持 JSON 和剪贴板导入导出。
- **只看本地文件**　点「本地文件」，通过 Android 系统选择器授权目录。无需配置 AList。下载完成的音视频也可离线播放。
- **在电脑上看**　打开视频，选择「更多 → 局域网分享本集 → 开始分享这一集」。在同一局域网的电脑上打开显示的链接，或让另一台设备扫码。

## 三种局域网分享方式

| 想做什么 | 手机上的入口 | 接收端能访问什么 |
| --- | --- | --- |
| 看正在播放的影片 | 视频 → 更多 → 局域网分享本集 | 当前影片。有明确父目录时，还可浏览同目录文件并切集，不进入子目录 |
| 浏览整季剧集或一组文件 | 文件夹菜单 → 局域网分享文件夹 | 选中的目录及子目录，可逐级浏览、播放、下载 |
| 在电脑收藏一个常用入口 | 设置 → 局域网网页端 | 服务器、本地已授权目录和收藏。支持图片、文本预览、音视频播放和下载 |

网页端可自动识别手机 IP，默认端口 `5244`，支持 `1024–65535`。单集和文件夹分享使用临时链接。网页端可独立运行，通知栏可以停止全部分享。

> **只在可信局域网使用。** 网页端使用 HTTP，能访问该地址的设备可以浏览共享内容。固定入口的范围较大，请按需开启，用后停止。请勿把端口直接映射到公网。完整服务器备份含密码，剪贴板编码可还原，请勿公开。

## 播放、阅读与整理

| 功能 | 使用体验 |
| --- | --- |
| 视频与音频 | 支持 MP4、MKV、AVI 等常见媒体，提供字幕、音轨、倍速、播放记录和画中画。可自定义左右区域调亮度或音量、中间区域切集等手势 |
| DVD ISO | 从本地或支持 HTTP Range 的服务器按段读取主影片，按 DVD 播放链选择时长最长的内容。镜像末尾缺失时，可选择「播放可读取部分」 |
| 浏览器播放 | 优先由浏览器直接解码。WMV、ASF、DVD ISO 自动走手机兼容播放。支持同目录选集、拖动定位、键盘控制和独立手势设置 |
| 图片与漫画 | 按文件名自然排序，支持纵向连读、逐张翻页、双击缩放、适宽、适屏与铺满。可按目录记住阅读偏好 |
| 文件管理 | 列表与网格、收藏、隐藏文件夹、拖动排序、下载进度和自定义导航栏。手动排序仅改变客户端显示顺序 |
| 视频封面 | 支持服务器、本地目录和已完成下载的预览图。AVI 可用兼容抽帧，支持管理及导出缩略图缓存 |
| 可选功能 | 内置仅面向本应用的代理、诊断日志和可选 Root 共享保活。浏览、播放及普通分享均无需 Root |

### 使用边界

- DVD 支持面向未加密的常见 DVD-Video 镜像。暂不支持蓝光、光盘菜单、解密或多角度交错结构。部分播放会在首个缺口前停止，不会修改原文件。
- 实际播放取决于封装、编码、设备和浏览器能力。手机兼容转换需要额外时间与电量，推荐使用 ARM64 设备。画中画需要系统支持并允许。
- 后台恢复受系统省电策略影响。普通视频切到后台后会停止加载，返回时可手动继续。画中画和后台音频有各自的设置。

## 1.11.7 更新重点

- 前台恢复期间点暂停或退出时，旧请求不会再启动播放。连续操作以最后一次播放或暂停为准。
- 网页定位超时会退出拖动预览，显示实际播放位置。拖动时松开方向键不会提前跳转。
- 固定网页地址会重新加载新版界面脚本和样式，保留解码器缓存。

更多版本变化见 [CHANGELOG](CHANGELOG.md)。

## 从源码构建

这是基于 [xlist-io/xlist 的 3604246](https://github.com/xlist-io/xlist/commit/36042461a66928e62d8981bcb4aa5496efb4dd4f) 开发的社区分支，当前维护和验证以 Android 为主。`master` 保留上游基线，`release/1.11.7` 包含本版源码。Android 包名为 `io.xlist.rebuild`，可与上游原版并存，账号和数据分别保存。

准备 Flutter **3.24.5**、JDK **17**、Android SDK 与 Build Tools **34**。在项目根目录执行以下命令。

```sh
git clone --branch release/1.11.7 https://github.com/liangcheng060126-spec/xlist-refactored.git
cd xlist-refactored
flutter pub get --enforce-lockfile
flutter build apk --release --no-pub --target-platform android-arm64 --tree-shake-icons
```

产物位于 `build/app/outputs/flutter-apk/app-release.apk`。当前 Gradle 配置使用本机调试签名。自行发布前请配置自己的签名并妥善备份，覆盖安装需要包名和签名一致。仓库不包含私有签名密钥。

### 回归测试

```sh
flutter test --no-pub
node test/native/seek-bar-test.cjs
```

Windows 下，若 Flutter SDK 放在仓库同级的 `tools/flutter`，安装 JDK 17 并配置 `JAVA_HOME`、Node.js 22 后，可运行 `dev.cmd verify-playback`，依次检查 Flutter 播放流程、Java 分享服务和网页交互。附加 `-Device <ADB序列号>` 可在 Android 独立进程中用回环数据检查并发关闭。详见[验证说明](README_zh.md#验证范围)。

## 来源与许可

感谢 [Xlist 原作者与贡献者](https://github.com/xlist-io/xlist/graphs/contributors)。本分支遵循 [GNU GPL v3](LICENSE)。本地播放器基于 [fijkplayer](packages/fijkplayer/LICENSE)，浏览器播放器和兼容转换使用 libmedia、HLS.js、FFmpegKit 等组件。第三方组件分别遵循其原有许可。

[网页播放与转码依赖](THIRD-PARTY-LAN-SHARE.md) · [代理依赖](THIRD-PARTY-PROXY.md)
