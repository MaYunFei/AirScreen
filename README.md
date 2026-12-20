# AirScreen

[简体中文](README_CN.md) · [Download](https://github.com/fcwenmingxing/AirScreen/releases/latest)

A windowed AirPlay and DLNA receiver for macOS. Cast your phone's screen or video to a resizable Mac window and keep using your Mac at the same time.

## Why AirScreen?

macOS already offers an AirPlay receiver. AirScreen focuses on a different workflow: receiving content in a normal desktop window, with optional always-on-top and full-screen modes. It was created for situations where the built-in receiving experience takes over the screen and gets in the way of working on the receiving Mac. This describes the project's motivation, not a claim about every macOS version or configuration.

## Features

- AirPlay screen mirroring with audio, and AirPlay direct video playback.
- DLNA/UPnP discovery, video playback, playback control, volume, mute and state notifications.
- Resizable player, always-on-top, full screen, Space to play/pause, ←/→ to seek ±10 seconds, [/] to step the playback speed gear (kept until changed again) and = to reset it to 1×, and controls that hide after five seconds of inactivity.
- Current/total time, live seek-time preview, ±10-second controls and playback speed for supported on-demand media.
- Copy the current video URL with visible confirmation.
- Menu-bar operation; the Dock icon appears while a window is open.
- 13 languages, following the system by default, with an in-app language selector.
- Optional debug logging and export of the last 30 minutes.

## Install and use

Requires macOS 13 or later. Download `AirScreen.0.3.5.dmg` from [Releases](https://github.com/fcwenmingxing/AirScreen/releases), open it, and drag the app to Applications. The universal package includes Intel and Apple silicon executables; Apple silicon has been cross-compiled and architecture-checked, but has not yet been tested on physical Apple silicon hardware.

The current app bundle is named `AirSreen.app` for historical reasons. Builds are ad hoc signed, not Apple-notarized. If macOS blocks a trusted download, use its Privacy & Security approval flow.

Keep the phone and Mac on the same LAN, allow local network access, then select the receiver in Screen Mirroring or the sending app's cast menu. Settings are available from the menu bar. Restart the app after changing its language.

## Current limitations

- Download/save MP4 and the Download Tasks entry are hidden in 0.3.5 while reliability is being improved.
- No Google Cast, screen recording or DRM bypass. Media support depends on AVFoundation and the sender; compatibility with every video app is not guaranteed.
- Live streams do not offer seeking or playback-speed changes. Episode navigation is disabled when the sender supplies no episode queue.
- VPN/virtual interfaces, multicast filtering, expiring URLs and phone-side media proxies can affect discovery or playback.
- Debug logs may contain media URLs; review them before sharing.

## Build

Install Xcode/Command Line Tools, make, Perl, curl and Python 3. Initial dependency downloads require internet access.

```sh
git clone https://github.com/fcwenmingxing/AirScreen.git
cd AirScreen
bash Scripts/package.sh
```

The scripts pin and verify dependency archives. An Intel build host produces the universal DMG; an Apple silicon host produces its native app and ZIP. Outputs are under `dist/`. No Homebrew or Python runtime is needed to run the resulting app. Test harnesses live in `Tests/`; some media tests additionally require ffmpeg/ffprobe. Older download-UI tests assume the now-hidden download entry and need updating before use with 0.3.5.

## Acknowledgements

DLNA compatibility work references [LeanCast](https://github.com/addozhang/leancast). Many thanks to **addozhang** for making this project open source and sharing its implementation and compatibility insights.

Thanks also to UxPlay, FFmpeg, OpenSSL, libplist and their contributors. See [third-party notices](THIRD_PARTY.md).

## License

Original AirScreen application code is available under [Apache-2.0](LICENSE). The AirPlay engine integration and UxPlay-derived patches use GPL-3.0; bundled third-party components retain their own licenses. The whole DMG is **not exclusively Apache-2.0**. See [NOTICE](NOTICE), [THIRD_PARTY.md](THIRD_PARTY.md) and [LICENSES](LICENSES). Releases include corresponding sources for the bundled engines.
