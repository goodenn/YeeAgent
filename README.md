# YeeAgent · iOS 社区版

[English](README.en.md) · [项目说明与测试](YEEAGENT.md) · [许可证](LICENSE)

适用于 iOS / iPadOS 17 及更高版本。以 Muse 多账号网页会话、轻量聊天和 ChatGPT Dot 为主要使用场景。每个网页账号使用独立的 WebKit 数据容器。请勿把真实账号数据、Cookie 或授权信息提交到仓库或 CI 日志。

## 构建与验证

- 将本目录作为仓库根目录，保留隐藏的 `.github` 目录。手动运行 [YeeAgent iOS (Community)](.github/workflows/yeeagent-ios.yml)，下载未签名的 arm64 IPA。安装前需自行签名。
- [构建脚本](scripts/build-ios-ipa.sh) 需要 macOS 和 Xcode。GitHub 的 WebKit 夹具不能替代 iPhone 上的登录、外链、键盘和侧滑验收。
- 使用 Node 22.13+ 在根目录运行 `node scripts/test-ios-direct.mjs`、`node scripts/profile-test/ios-014.mjs` 和 `node scripts/profile-test/ios-015.mjs`，可离线检查聊天、键盘、侧滑和消息链接。
- 从旧版升级到 0.10.15 时，请保持相同的应用标识和签名团队。iOS 首次读取 Dot 旧凭据时会迁移到钥匙串，读回确认后删除旧文件。降级或更换签名可能需要重新登录。启用账号同步仍可能传输凭据。
- [自建同步服务](sync-server/README.md) 是可选组件，不是构建 IPA 的前置条件。

## 来源与变更

本项目是 [叠号 / Multi-Agent Account Manager](https://github.com/ldjx7/multi-agent-account-manager) 的独立衍生版，不是任何 AI 平台的官方客户端。iOS 版变更见 [YEEAGENT.md](YEEAGENT.md)。本次清理移除了上游宣传站、截图、社群二维码和赞赏名单功能。保留 [Apache-2.0 许可证](LICENSE) 和[上游隐私说明](PRIVACY.md)；后者描述上游版本，不能代替本项目的网络行为审查。

上游参考：[qybaihe/botark](https://github.com/qybaihe/botark)（原生协议）、[Resinat/Resin](https://github.com/Resinat/Resin)（代理路由）。感谢 [LINUX DO](https://linux.do/) 社区。
