# Third-party components

The root Apache-2.0 license covers original application code, not all components of the bundled DMG. Third-party notices and licenses are preserved in LICENSES and in the app bundle.

| Component | Version | License / source |
| --- | --- | --- |
| LeanCast (DLNA reference) | Reference project | Apache-2.0 — https://github.com/addozhang/leancast |
| UxPlay AirPlay engine | 1.73.6 | GPL-3.0 — https://github.com/FDH2/UxPlay |
| PlayFair / llhttp | Bundled with UxPlay | Respective licenses in LICENSES |
| OpenSSL | 3.6.2 | Apache-2.0 — https://github.com/openssl/openssl |
| libplist / libcnary | 2.7.0 | LGPL-2.1 and component notices — https://github.com/libimobiledevice/libplist |
| FFmpeg | 8.1.3 | LGPL-2.1-or-later (no GPL configuration) — https://ffmpeg.org |
| VLCKit (optional direct-stream playback engine) | 3.6.0 | LGPL-2.1 — https://github.com/videolan/vlckit |

AirPlay integration and modifications in Engines/AirPlay are distributed under GPL-3.0. The video-http.patch and media-context.patch files document AirScreen's changes to UxPlay (December 2026). The helper is a separate executable communicating with the macOS UI over pipes. Do not describe the complete distributed application as exclusively Apache-2.0.

Each binary release includes a corresponding-source archive with the application source, patches, build scripts, and exact upstream source archives used for the engines. Extract it, place the archives from upstream/ in .cache/, and run Scripts/package.sh on an Intel Mac with Xcode and the listed build prerequisites. The scripts verify upstream checksums, apply the patches, and compile the engines. The FFmpeg executable is independently replaceable/rebuildable; libplist is rebuildable from the included sources. The application uses ad hoc signing, with no installation keys required to use a rebuilt version.
