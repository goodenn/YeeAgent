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

## YeeAgent 0.10.15 — upgrade and device checks

- Muse: verify an ordinary article link, a delayed popup, a redirect, an OAuth connector and an attachment. Public links that leave WebKit do not inherit app cookies or the per-account proxy. Check a Markdown link containing nested parentheses in lightweight chat.
- Test a multiline editor with Chinese composition, keyboard dismissal, and a cancelled edge swipe. Returning must preserve the account list and must not discard a dirty form.
- With disposable A/B profiles, test cold launch, a manual status refresh, copy/export, clear and delete. A transient auth error is not proof that the user logged out. Respect a paused profile rather than retrying a challenge.
- iOS Dot credentials migrate from the per-profile JSON file to Keychain when read. The legacy file is removed only after read-back verification. Use the same bundle identifier and signing team for upgrades; keep a way to reauthorize. Downgrading cannot recover credentials from the old file. Explicit account sync can still include login material.
- Confirm Dot can refresh quota without browser cookies. Check lock/unlock, a cancelled login, deletion and stale refresh completion. Host-side Rust tests use an in-memory Keychain substitute, not Apple Security services.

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

## YeeAgent 0.9.19 — profile privacy update (derived from upstream 0.9.18)
- iOS 17+ reads the persistent WebKit profile directly; no automatic recovery from legacy JSON cookies.
  The duplicate is removed on open/import/delete. A profile with no live cookies must sign in again.
- Profile UUID, switch sequence and view instance guard native callbacks; popup must share the same
  WebKit store, and delayed downloads are discarded or saved under the originating profile.
  Files explicitly downloaded are user-owned exports and remain in Downloads/<profile UUID>.
- Native protocol reads validate the registered provider/UUID; no iOS read from desktop Cookie cache.
  Missing, conflicted, deleted or safety-paused profiles do not supply credentials. iOS does not
  automatically try another protocol account after an auth/restriction failure.
- A strong identity mismatch, HTTP 403/429 or a visible security prompt pauses automatic checks and
  credential reads; manually review and explicitly reload. If a service does not expose a reliable
  signed-in identity, no claim of identity validation is made. Group conversations explicitly shared
  by the user are not treated as private, separate chats.
- No fingerprint-spoofing, account warming, or limit-avoidance features were added.

### Local dummy acceptance tool
Run python3 scripts/profile-test/server.py on a Mac to serve a disposable loopback fixture.
For iPhone on your own LAN, provide --bind <LAN-IP> --cert <trusted-cert> --key <key>;
add the HTTPS fixture as a custom website with two dummy Profiles. Do not use real credentials.
Set A, set B, switch, reopen, open popup, clear/delete A, verify B's cookie, localStorage and
IndexedDB remain B. Try the fixture's HTTP 403/429; verify no credential export or automatic retry
and check the user-visible pause. Exercise a delayed callback and close/reopen on the phone.
CI tests the pure safety policy and macOS WebKit A/B storage against the loopback fixture; it
does not substitute for iOS 17.0 hardware tests or prove all provider-specific response handling.

## YeeAgent 0.10.0
Based on public upstream v0.10.0 (1b93ba5f7ccfaf2ddbdcc0418fa55d42761774b8), merged with prior YeeAgent privacy and branding changes. Retains the same bundle ID and iOS 17.0 target. No upstream sponsor, welfare, official update, telemetry, or private extension configuration.
- Muse only records explicit identity fields from authenticated same-origin account responses. No chat-body or typed-login email is treated as verified; if there is no reliable email, the profile is labelled 已登录账号 (user can rename it).
- Settings > 平台管理 controls local visibility for supported providers without deleting account data. Unsupported Instinct and Grok remain hidden and unavailable. A hidden platform cannot be selected or used to add accounts through the native manager; iOS protocol cookie reads are blocked.
- iOS does not automatically select another Muse account after provider limits or quota conditions.
- Actual iPhone upgrade and Muse account email extraction depend on the provider returning data and remain device verification tasks.
