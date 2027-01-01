# YeeAgent · iOS community edition

[简体中文](README.md) · [Project history and tests](YEEAGENT.md) · [License](LICENSE)

YeeAgent targets iOS and iPadOS 17 or later. It supports isolated Muse web sessions, lightweight chat and ChatGPT Dot. Each web profile uses a separate WebKit data store. Keep real account data, cookies and authorization material out of this repository and CI logs.

## Build and test

- Use this folder as the repository root, including the hidden `.github` directory. Run [YeeAgent iOS (Community)](.github/workflows/yeeagent-ios.yml) manually. Sign the unsigned arm64 IPA before installing it.
- The [build script](scripts/build-ios-ipa.sh) requires macOS and Xcode. WebKit fixtures do not replace testing sign-in, outbound links, keyboard layout and gestures on an iPhone.
- Run `node scripts/test-ios-direct.mjs`, `node scripts/profile-test/ios-014.mjs` and `node scripts/profile-test/ios-015.mjs` from this directory with Node 22.13+ for offline chat and UI checks.
- The [self-hosted sync server](sync-server/README.md) is optional and is not required to build the IPA.

## Attribution and changes

An independent derivative of [Diehao / Multi-Agent Account Manager](https://github.com/ldjx7/multi-agent-account-manager), not an official client of any AI provider. See [YEEAGENT.md](YEEAGENT.md) for iOS changes. This cleanup removes the upstream marketing site, screenshots, community QR codes and supporter list feature. The [Apache-2.0 license](LICENSE) and [upstream privacy notes](PRIVACY.md) are retained. The latter describe upstream editions, not a network audit of this fork.

Upstream references: [qybaihe/botark](https://github.com/qybaihe/botark) and [Resinat/Resin](https://github.com/Resinat/Resin). Thanks to the [LINUX DO](https://linux.do/) community.
