# LAN browser playback

## Browser-side original stream engine (1.4.0)

The default mode now relays original source bytes through BrowserMediaSource;
it creates no FFprobe/FFmpeg session, HLS segment or conversion directory.
The receiver runs the unmodified @libmedia/avplayer-ui 1.3.1 UMD bundle and its
dynamic chunks. MSE is preferred when its codec check passes; baseline Wasm
decoders allow software decoding without SharedArrayBuffer on private HTTP
origins. Actual format/codec support varies; the previous phone compatibility
mode remains available by disabling “浏览器直接解码” before sharing again.

Official source and corresponding tagged decoder distribution:
https://github.com/zhaohappy/libmedia/tree/v1.3.1
https://registry.npmjs.org/@libmedia/avplayer-ui/-/avplayer-ui-1.3.1.tgz

UI npm archive SHA-256:
`5b06fb7c87e48d47d1199af523ef716f7ecccd319ec44ce8420632a428fbd030`.
Wasm files were checked against Git blob SHA-1 values in that tag's tree before
bundling. No browser-side encoder is shipped. LGPL-3.0-or-later, copyright
2024-present Gaoxing Zhao; COPYING.LGPLv3 and dependency licenses are bundled
under assets/lan_share/player. The separate JS/WASM files are unmodified and
replaceable. Codec identifier data are derived from the same libmedia tag.

Upstream FFmpeg codec build instructions and customized source:
https://github.com/zhaohappy/libmedia/blob/v1.3.1/site/docs/guide/compile-wasm.en-US.md
https://github.com/zhaohappy/FFmpeg/tree/libmedia7.0

FFmpeg LGPL text and libvpx/dav1d/Speex/zlib notices accompany the assets, as do
MIT notices for common, cheap, yox, assjs and ass-compiler. The asset whitelist
is player-assets.json; arbitrary filesystem paths and unlisted assets are not
served. Scripts/decoders are cacheable software; media remains no-store.
All playback resources come from the phone, with no external CDN at runtime.

The following sections document the retained phone compatibility mode.

The app bundles the unmodified `dist/hls.min.js` from the official HLS.js v1.7.4
release archive: https://github.com/video-dev/hls.js/releases/tag/v1.7.4

Archive: https://github.com/video-dev/hls.js/releases/download/v1.7.4/release.zip

Bundled script SHA-256:
`cfc70cc9e9fc63d071919e087670abc760c8fd1bc889b88588026e4d22193bbe`

License: Apache-2.0; upstream notices are retained in the script and in
`android/app/src/main/assets/lan_share/HLS-LICENSE.txt`.
Source: https://github.com/video-dev/hls.js/tree/v1.7.4

The HTML player and scripts are served from the phone, with no public CDN runtime
dependency. MP4 uses HTML5 video; HLS uses native browser HLS where available and
HLS.js otherwise. Version 1.3.0 also includes optional phone-side compatibility conversion.

Only the chosen episode and resources referenced by its HLS manifests are exposed
under a random 192-bit session path. Source credentials stay in process memory.
Range/HEAD requests support seeking when the source supports it. HLS manifests
are limited to 2 MiB, opaque resource mappings to 4096, and streaming workers to 8.
Stopping/restarting invalidates old paths and closes active clients. The listener
accepts private/link-local IPv4 and loopback clients only. Local data are streamed
from an already readable file/content URI; HTTP routes cannot choose paths.

With the per-app VPN enabled, only accepted sharing-client sockets are protected
from the VPN so LAN responses can reach the browser. Upstream remote video
requests still use the configured per-app VPN routes.

## FFmpegKit compatibility engine (1.3.0)

Community-maintained FFmpegKit `min-gpl` 7.1.7 LTS, GPL-3.0:
https://github.com/ffmpegkit-maintained/ffmpeg/releases/tag/v7.1.7-lts-android

Corresponding source and build scripts:
https://github.com/ffmpegkit-maintained/ffmpeg/tree/v7.1.7-lts-android

Bundled Android archive `ffmpeg-kit-min-gpl-7.1.7-arm64-v8a-x86_64.aar`:
SHA-256 `ecd83b4b674c55bda16df2527ddf1f98d62691f5ae8b41d7fe4b2faa1364bc2f`.
Its GPL and external library notices remain in the AAR's raw resources.
Only arm64-v8a and x86_64 support conversion; 32-bit devices can use raw sharing.
The bundled C++ runtime is selected from this archive, verified by hash against
both APK ABIs after packaging, for compatibility with the older native player.

Required Smart Exception 0.2.1 libraries (BSD-3-Clause):
https://github.com/tanersener/smart-exception
Maven Central `com.arthenica:smart-exception-java:0.2.1` SHA-256
`5b96aaa5f191dedbef72fb0c38f1a2b01807920afc0d92a75a2acd6e0cc7703c`;
`com.arthenica:smart-exception-common:0.2.1` SHA-256
`1cad0fb4dfa01755a014331b5ed199281d2c3fab5aca5c9d7abd0b41d0ec3f7b`.

Compatibility analysis prefers supported MP4/HLS passthrough, H.264/AAC remux,
then audio-only AAC conversion, then H.264/AAC software conversion. The last
profile limits the longest side to 1280 pixels, 30 fps, two codec threads and a
3 Mbit/s video target. Output uses a 24-segment rolling HLS playlist, deleting
old segments; a 192 MiB guard cancels runaway output. Whole-episode seeking
starts a new conversion at the chosen source time. Stop/restart cancels sessions
and removes that session's cache. The browser only receives token-scoped local
media paths, never upstream credentials. No executable or network CDN is
downloaded at runtime. Conversion consumes additional battery and CPU.

## LAN share QR codes (1.3.1)

`qr_flutter` 4.1.0 (BSD-3-Clause), https://pub.dev/packages/qr_flutter/versions/4.1.0
and `qr` 3.0.3 (BSD-3-Clause), https://pub.dev/packages/qr/versions/3.0.3.
Exact archive hashes are recorded in pubspec.lock. Their license texts are bundled
as `QR-FLUTTER-LICENSE.txt` and `QR-DART-LICENSE.txt` in the LAN share assets.
Generation runs entirely on-device using the selected LAN playback URL, with no
external QR service or camera/storage permission. The QR is withdrawn if that
share stops or its address disappears while the dialog is open.
