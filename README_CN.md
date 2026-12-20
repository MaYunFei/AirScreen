# AirScreen

[English](README.md) · [下载](https://github.com/fcwenmingxing/AirScreen/releases/latest)

以窗口形式显示投屏内容的 macOS AirPlay / DLNA 接收器。把手机屏幕或视频投到可调整大小的窗口中，同时继续操作 Mac。

## 为什么做 AirScreen？

macOS 已经内置 AirPlay 接收功能。AirScreen 专注于普通桌面窗口中的投屏体验，支持可选置顶和全屏。项目源于这样的使用需求：系统自带的接收体验占据屏幕时，会影响继续操作接收端 Mac。这里描述的是项目动机，并不是断言所有 macOS 版本和配置都存在相同限制。

## 功能

- AirPlay 屏幕镜像及声音接收、AirPlay 视频直投。
- DLNA/UPnP 发现、视频播放、播放控制、音量、静音和状态通知。
- 窗口缩放、置顶、全屏、空格播放/暂停、←/→ 快退/快进 10 秒、[ / ] 逐挡调整倍速（调整后持续生效）、= 恢复 1×；鼠标静止 5 秒后隐藏控制栏。
- 当前/总时长、拖动目标时间预览、前后 10 秒和支持点播视频的倍速控制。
- 复制当前视频链接并显示操作反馈。
- 菜单栏运行，有窗口时显示 Dock 图标。
- 13 种语言，默认跟随系统，可在设置中选择语言。
- 可选 Debug 日志及最近 30 分钟日志导出。

## 安装与使用

需要 macOS 13 或更高版本。从 [Releases](https://github.com/fcwenmingxing/AirScreen/releases) 下载 `AirScreen.0.3.5.dmg`，打开后将应用拖到“应用程序”。通用安装包包含 Intel 与 Apple 芯片可执行程序；Apple 芯片版本已交叉编译并校验架构，尚未进行 Apple 芯片实机测试。

由于历史命名，应用包目前叫 `AirSreen.app`。当前构建采用临时签名，未经 Apple 公证。如果系统阻止了可信来源的下载，请通过“隐私与安全性”中的系统批准流程打开。

手机与 Mac 保持同一局域网，允许本地网络访问，然后在手机“屏幕镜像”或视频 App 的投屏菜单中选择接收器。通过菜单栏打开设置；修改语言后重新启动应用生效。

## 当前限制

- 0.3.5 暂时隐藏下载/保存 MP4 按钮与“下载任务”入口，待可靠性改善后再开放。
- 不支持 Google Cast、屏幕录制或绕过 DRM。格式支持取决于 AVFoundation 与发送端，不保证兼容所有视频 App。
- 直播不提供定位或倍速；发送端没有提供剧集队列时，上一集/下一集不可用。
- VPN/虚拟网卡、组播过滤、过期链接和手机媒体代理可能影响设备发现或播放。
- Debug 日志可能包含媒体链接，分享前请先检查。

## 构建

安装 Xcode/Command Line Tools、make、Perl、curl 和 Python 3；首次下载依赖需要联网。

```sh
git clone https://github.com/fcwenmingxing/AirScreen.git
cd AirScreen
bash Scripts/package.sh
```

脚本固定依赖版本并校验源码归档。Intel 构建机可生成通用 DMG；Apple 芯片构建机生成本机架构应用和 ZIP。产物位于 `dist/`，运行应用不依赖 Homebrew 或 Python。测试位于 `Tests/`；部分媒体测试额外需要 ffmpeg/ffprobe。旧下载 UI 测试假定下载入口可见，用于 0.3.5 前需要更新这一假设。

## 致谢

DLNA 兼容性实现参考了 [LeanCast](https://github.com/addozhang/leancast)。感谢 **addozhang** 开源这一项目，分享实现方式与投屏兼容性经验。

也感谢 UxPlay、FFmpeg、OpenSSL、libplist 及其贡献者。详见[第三方声明](THIRD_PARTY.md)。

## 许可证

AirScreen 原创应用代码使用 [Apache-2.0](LICENSE)。AirPlay 引擎集成和基于 UxPlay 的补丁使用 GPL-3.0；打包的第三方组件保留各自许可证。整个 DMG **并非仅使用 Apache-2.0**。详见 [NOTICE](NOTICE)、[THIRD_PARTY.md](THIRD_PARTY.md) 和 [LICENSES](LICENSES)。Release 附有内置引擎的对应源码。
