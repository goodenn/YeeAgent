# YeeAgent (community iOS edition)

A separately branded, privacy-focused derivative of [叠号](https://github.com/ldjx7/multi-agent-account-manager),
based on upstream v0.9.18 (58ac3cf892e4cd50cbb59d258458f449fdb88c24). Apache-2.0, original license
and attribution retained. The changes here do not include the upstream proprietary Pro extension.
This is an independent project, not an official client of any AI provider.

- iOS/iPadOS 17+ only for this build; independent bundle identifier com.yeenexus.yeeagent.
- Account-first UI, reduced decoration; wide iPad views use a navigation sidebar.
- Ads, announcements, official telemetry, upstream hot updates and upstream relay disabled.
- Only explicitly configured sync and service connections are intended. Local diagnostics remain.
- Existing public WebKit per-account data-store behavior is retained. No claim about a
  provider's account enforcement or avoidance of its terms.
- Do not put credentials or production account data in the repository or CI logs.

## Build
Use the YeeAgent iOS workflow (manual trigger or push to yeeagent/ios-community).
It builds an unsigned arm64 IPA and attaches it and its SHA-256 hash as a workflow artifact.
No Apple Developer certificate is required for building; installation requires an appropriate
supported signing method. GitHub runner is not an iPhone: physical-device checks are separate.

## Acceptance checklist
1. Fresh install alongside the upstream app; confirm brand, icons and separate data container.
2. With a local dummy web test service, create A and B profiles; give each distinct cookie,
   localStorage and IndexedDB values. Switch A→B→A, background/foreground and relaunch. Check
   each sees only its own values. Delete A and repeat B; B remains intact.
3. Without real credentials, use dummy account-specific cached requests and chat histories;
   check that only the selected account is shown and that deletion cannot clear another profile.
4. Test iPhone and iPad, light/dark, narrow and wide, Chinese glyphs, keyboard and large text.
5. Capture outbound network during fresh launch and idle; no marketing, telemetry or upstream
   update calls. Explicitly configure a test sync endpoint, verify user-initiated sync only.
6. Test actual permitted service login separately. The automated IPA archive check alone
   does not certify runtime isolation, service compatibility, or installation.
