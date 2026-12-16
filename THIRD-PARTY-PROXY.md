# Embedded VMess core

Xlist is distributed under GPL-3.0. The embedded core is an unmodified official
AndroidLibXrayLite release, with its own LGPL-3.0 license and Xray-core MPL-2.0 license.
License copies accompany the AAR in `android/app/libs/`.

- Artifact: `libv2ray-v26.10.17.aar`
- Source / rebuild instructions: https://github.com/2dust/AndroidLibXrayLite/tree/v26.10.17
- Download: https://github.com/2dust/AndroidLibXrayLite/releases/download/v26.10.17/libv2ray.aar
- SHA-256: `fd6cb61fed873e465c3064327dffbcb22dc3fd78260d162ec9e868db2582495f`
- Xray-core revision: `92ccc939aaf4`
- Xray source: https://github.com/XTLS/Xray-core/tree/92ccc939aaf4

TCP/HTTP compatibility note: upstream `AuthenticatorRequest.Build` replaces its
entire default header list if any custom header is supplied. The app's explicit
HTTP request must include the normal User-Agent, Connection, Accept-Encoding and
Pragma fields alongside Host. Reference:
https://github.com/XTLS/Xray-core/blob/92ccc939aaf4/infra/conf/transport_method.go

The library is a separate, replaceable local Gradle dependency. Rebuilding Xlist
against a compatible replacement AAR is supported; no signing-key checks or
obfuscation prevent replacing it. No third-party Flutter VPN plugin or tun2socks
binary is incorporated.

Routing uses Android VpnService with only `io.xlist.rebuild` in the allowed app
list, full IPv4/IPv6 routes, and no private-address exclusions. The core's VMess
TCP transport uses a random-password, loopback-only SOCKS bridge. That bridge
accepts only the selected node's resolved endpoint and protects its sockets via
VpnService.protect. Application destinations never use a direct outbound.

Android 7.0 / API 24 or newer is required by the bundled core. VMess AEAD with
alterId=0 is supported; TCP, WebSocket, gRPC and HTTPUpgrade may use verified TLS.
Nodes are encrypted at rest with Android Keystore AES-GCM. Starting the VPN
requires the ordinary Android VPN consent dialog and does not require root.
