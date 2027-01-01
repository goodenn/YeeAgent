import Foundation
import Network
import Tauri
import UIKit
import WebKit

struct MobileAccountSessionSpec {
  let providerId: String
  let providerName: String
  let uuid: String
  let alias: String
  let autoAlias: Bool
  let expectedEmail: String?
  let entryUrl: String
  let allowedHosts: [String]
  let proxyUrl: String?
  let timezone: String?
  let timezoneInitScript: String?
  let switchSeq: UInt64
  let viewInstanceId: UInt64
  let isColdStart: Bool
  let desktopBridgeScript: String?
}

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(_ target: WKScriptMessageHandler) {
    self.target = target
  }
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

final class LegacyCookieVault {
  static let shared = LegacyCookieVault()

  private struct StoredCookie: Codable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let secure: Bool
    let httpOnly: Bool
    let sameSite: String?
    let expiresAt: Double?
  }

  private let lock = NSLock()
  private let baseDir: URL

  private init() {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    baseDir = appSupport.appendingPathComponent("maam_ios16_profiles", isDirectory: true)
    try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
  }

  private func fileUrl(for uuid: String) -> URL {
    let clean = uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return baseDir.appendingPathComponent("\(clean).json")
  }

  func listProfileUuids() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    guard let entries = try? FileManager.default.contentsOfDirectory(
      at: baseDir,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }
    return entries.compactMap { url -> String? in
      guard url.pathExtension.lowercased() == "json" else { return nil }
      let stem = url.deletingPathExtension().lastPathComponent.lowercased()
      return UUID(uuidString: stem) != nil ? stem : nil
    }
  }

  func hasProfile(uuid: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return FileManager.default.fileExists(atPath: fileUrl(for: uuid).path)
  }

  func loadCookies(uuid: String) -> [HTTPCookie] {
    lock.lock()
    defer { lock.unlock() }
    return loadCookiesLocked(uuid: uuid)
  }

  private func loadCookiesLocked(uuid: String) -> [HTTPCookie] {
    guard let data = try? Data(contentsOf: fileUrl(for: uuid)),
          let items = try? JSONDecoder().decode([StoredCookie].self, from: data) else {
      return []
    }
    let now = Date().timeIntervalSince1970
    var result: [HTTPCookie] = []
    for item in items {
      if let exp = item.expiresAt, exp <= now {
        continue
      }
      var props: [HTTPCookiePropertyKey: Any] = [
        .name: item.name,
        .value: item.value,
        .domain: item.domain,
        .path: item.path.isEmpty ? "/" : item.path,
      ]
      if let exp = item.expiresAt {
        props[.expires] = Date(timeIntervalSince1970: exp)
      }
      if item.secure {
        props[.secure] = "TRUE"
      }
      if item.httpOnly {
        props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
      }
      if let ss = item.sameSite?.lowercased() {
        if ss == "lax" {
          props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
        } else if ss == "strict" {
          props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
        }
      }
      if let cookie = HTTPCookie(properties: props) {
        result.append(cookie)
      }
    }
    return result
  }

  func saveCookies(uuid: String, cookies: [HTTPCookie]) {
    guard !cookies.isEmpty else {
      return
    }
    lock.lock()
    defer { lock.unlock() }
    var merged = loadCookiesLocked(uuid: uuid).filter { old in
      let oldDom = old.domain.lowercased()
      return !cookies.contains { inc in
        inc.name == old.name
          && inc.domain.lowercased() == oldDom
          && inc.path == old.path
      }
    }
    merged.append(contentsOf: cookies)
    try? saveCookiesLocked(uuid: uuid, cookies: merged)
  }

  private func saveCookiesLocked(uuid: String, cookies: [HTTPCookie]) throws {
    let now = Date().timeIntervalSince1970
    let items: [StoredCookie] = cookies.compactMap { cookie in
      if let exp = cookie.expiresDate, exp.timeIntervalSince1970 <= now {
        return nil
      }
      var sameSite: String? = nil
      if let ss = cookie.sameSitePolicy?.rawValue.lowercased(), ss == "lax" || ss == "strict" || ss == "none" {
        sameSite = ss
      }
      return StoredCookie(
        name: cookie.name,
        value: cookie.value,
        domain: cookie.domain.lowercased(),
        path: cookie.path.isEmpty ? "/" : cookie.path,
        secure: cookie.isSecure,
        httpOnly: cookie.isHTTPOnly,
        sameSite: sameSite,
        expiresAt: cookie.expiresDate?.timeIntervalSince1970
      )
    }
    try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(items)
    try data.write(to: fileUrl(for: uuid), options: .atomic)
  }

  func mergeAndSaveCookies(
    uuid: String,
    incoming: [HTTPCookie],
    replaceConflicts: [(String, String, String)],
    clearHosts: [String] = []
  ) throws {
    lock.lock()
    defer { lock.unlock() }
    var merged = loadCookiesLocked(uuid: uuid).filter { old in
      let oldName = old.name
      let oldDom = old.domain.lowercased()
      let cleanDom = oldDom.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
      if !clearHosts.isEmpty && clearHosts.contains(where: {
        let ch = $0.trimmingCharacters(in: CharacterSet(charactersIn: " .")).lowercased()
        return !ch.isEmpty && (cleanDom == ch || cleanDom.hasSuffix("." + ch))
      }) {
        return false
      }
      if replaceConflicts.contains(where: { $0.0 == oldName && $0.1 == oldDom && $0.2 == old.path }) {
        return false
      }
      return !incoming.contains(where: {
        $0.name == oldName && $0.domain.lowercased() == oldDom && $0.path == old.path
      })
    }
    merged.append(contentsOf: incoming)
    try saveCookiesLocked(uuid: uuid, cookies: merged)
  }

  func purgeProfile(uuid: String) throws {
    guard UUID(uuidString: uuid) != nil else { throw NSError(domain: "YeeAgentProfile", code: 1) }
    lock.lock()
    defer { lock.unlock() }
    let url = fileUrl(for: uuid)
    do { try FileManager.default.removeItem(at: url) }
    catch let error as CocoaError where error.code == .fileNoSuchFile {}
  }

  func deleteProfile(uuid: String) { try? purgeProfile(uuid: uuid) }
}

final class AccountSessionCoordinator {
  static let shared = AccountSessionCoordinator()

  private let lock = NSLock()
  private var eventChannel: Channel?
  private var latestSwitchSeq: UInt64 = 0
  private var activeSpec: MobileAccountSessionSpec?
  private var pausedProfiles = Set<String>()
  private var deletingProfiles = Set<String>()
  private weak var controllerRef: AccountWebViewController?

  private init() {}

  func setEventChannel(_ channel: Channel) {
    lock.lock()
    eventChannel = channel
    lock.unlock()
  }

  func attachController(_ vc: AccountWebViewController) {
    lock.lock()
    controllerRef = vc
    lock.unlock()
  }

  func detachController(_ vc: AccountWebViewController) {
    lock.lock()
    if controllerRef === vc {
      controllerRef = nil
    }
    lock.unlock()
  }

  func beginSession(_ spec: MobileAccountSessionSpec) -> AccountWebViewController? {
    lock.lock()
    defer { lock.unlock() }
    if spec.switchSeq < latestSwitchSeq || deletingProfiles.contains(spec.uuid.lowercased()) {
      return nil
    }
    latestSwitchSeq = spec.switchSeq
    activeSpec = spec
    return controllerRef
  }

  func isCurrent(_ switchSeq: UInt64, _ viewInstanceId: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let cur = activeSpec else { return false }
    return latestSwitchSeq == switchSeq
      && cur.switchSeq == switchSeq
      && cur.viewInstanceId == viewInstanceId
  }

  func isUuidActive(_ uuid: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return activeSpec?.uuid.lowercased() == uuid.lowercased()
  }

  func markProfilePaused(_ uuid: String) {
    lock.lock(); defer { lock.unlock() }
    pausedProfiles.insert(uuid.lowercased())
  }

  func resumeProfile(_ uuid: String) {
    lock.lock(); defer { lock.unlock() }
    pausedProfiles.remove(uuid.lowercased())
  }

  func mayReadProfile(_ uuid: String) -> Bool {
    lock.lock(); defer { lock.unlock() }
    let key = uuid.lowercased()
    return !pausedProfiles.contains(key) && !deletingProfiles.contains(key)
  }

  func beginDeleteProfile(_ uuid: String) -> Bool {
    lock.lock(); defer { lock.unlock() }
    let key = uuid.lowercased()
    guard activeSpec?.uuid.lowercased() != key, !deletingProfiles.contains(key) else { return false }
    deletingProfiles.insert(key)
    return true
  }

  func finishDeleteProfile(_ uuid: String) {
    lock.lock(); defer { lock.unlock() }
    deletingProfiles.remove(uuid.lowercased())
    pausedProfiles.remove(uuid.lowercased())
  }

  func activeWebViewIfMatching(uuid: String) -> WKWebView? {
    lock.lock()
    let matched = activeSpec?.uuid.lowercased() == uuid.lowercased()
    let vc = matched ? controllerRef : nil
    lock.unlock()
    guard let vc, let webView = vc.currentMainWebView, vc.isActiveProfileView(webView) else { return nil }
    if #available(iOS 17.0, *) {
      guard webView.configuration.websiteDataStore.identifier == UUID(uuidString: uuid) else { return nil }
    }
    return webView
  }

  func activeWebViewForSwitchSeq(_ switchSeq: UInt64) -> WKWebView? {
    lock.lock()
    let matched = latestSwitchSeq == switchSeq && activeSpec?.switchSeq == switchSeq
    let vc = matched ? controllerRef : nil
    lock.unlock()
    guard let vc, let webView = vc.currentMainWebView, vc.isActiveProfileView(webView) else { return nil }
    return webView
  }

  func markCommittedAndReveal(_ switchSeq: UInt64, title: String) {
    lock.lock()
    let cur = activeSpec
    let vc = controllerRef
    let valid = cur != nil && latestSwitchSeq == switchSeq && cur?.switchSeq == switchSeq
    lock.unlock()
    guard valid, let spec = cur else { return }
    vc?.revealCommittedSession(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, title: title)
  }

  func updateActiveProxy(switchSeq: UInt64, proxyUrl: String?) {
    lock.lock()
    let cur = activeSpec
    let vc = controllerRef
    let valid = cur != nil && latestSwitchSeq == switchSeq && cur?.switchSeq == switchSeq
    lock.unlock()
    guard valid else { return }
    vc?.applyUpdatedProxyUrl(proxyUrl)
  }

  func invalidateAndClose(_ nextSeq: UInt64) -> AccountWebViewController? {
    lock.lock()
    defer { lock.unlock() }
    if nextSeq < latestSwitchSeq {
      return nil
    }
    latestSwitchSeq = nextSeq
    activeSpec = nil
    return controllerRef
  }

  func hostMatchesAllowed(_ url: URL?, allowedHosts: [String]) -> Bool {
    guard let url = url,
          let scheme = url.scheme?.lowercased(),
          scheme == "https",
          let host = url.host?.lowercased(),
          !host.isEmpty else {
      return false
    }
    if allowedHosts.contains("*") {
      return true
    }
    return allowedHosts.contains { allowed in
      let clean = allowed.lowercased()
      return host == clean || host.hasSuffix(".\(clean)")
    }
  }

  func isGoogleOAuthHost(_ url: URL?) -> Bool {
    guard let host = url?.host?.lowercased() else { return false }
    return host == "accounts.google.com" || host.hasSuffix(".accounts.google.com")
  }

  func isGoogleAuthSupportHost(_ url: URL?) -> Bool {
    guard let host = url?.host?.lowercased() else { return false }
    let hosts = [
      "accounts.google.com",
      "accounts.youtube.com",
      "myaccount.google.com",
      "consent.google.com",
      "oauth2.googleapis.com",
      "gds.google.com",
      "apis.google.com",
      "ssl.gstatic.com",
      "www.gstatic.com",
    ]
    return hosts.contains { target in
      host == target || host.hasSuffix(".\(target)")
    }
  }

  private func sendEvent(switchSeq: UInt64, viewInstanceId: UInt64, _ payload: JsonObject) {
    lock.lock()
    let valid = activeSpec != nil
      && latestSwitchSeq == switchSeq
      && activeSpec?.switchSeq == switchSeq
      && activeSpec?.viewInstanceId == viewInstanceId
    let ch = valid ? eventChannel : nil
    lock.unlock()
    ch?.send(.dictionary(payload))
  }

  func emitPageCommitVisible(spec: MobileAccountSessionSpec, url: String) {
    sendEvent(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, [
      "kind": "pageCommitVisible",
      "providerId": spec.providerId,
      "uuid": spec.uuid,
      "switchSeq": spec.switchSeq,
      "viewInstanceId": spec.viewInstanceId,
      "url": url,
    ])
  }

  func emitIdentityDetected(
    spec: MobileAccountSessionSpec,
    identity: String,
    displayHint: String?,
    avatarUrl: String?,
    quotaText: String?,
    quotaPercent: Int?,
    quotaDetailJson: String?
  ) {
    var payload: JsonObject = [
      "kind": "identityDetected",
      "providerId": spec.providerId,
      "uuid": spec.uuid,
      "switchSeq": spec.switchSeq,
      "viewInstanceId": spec.viewInstanceId,
      "identity": identity,
    ]
    if let displayHint { payload["displayHint"] = displayHint }
    if let avatarUrl = avatarUrl, !avatarUrl.isEmpty { payload["avatarUrl"] = avatarUrl }
    if let quotaText = quotaText, !quotaText.isEmpty { payload["quotaText"] = quotaText }
    if let quotaPercent = quotaPercent { payload["quotaPercent"] = quotaPercent }
    if let quotaDetailJson = quotaDetailJson, !quotaDetailJson.isEmpty {
      payload["quotaDetailJson"] = quotaDetailJson
    }
    sendEvent(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, payload)
  }

  func emitProfileCheck(_ spec: MobileAccountSessionSpec, paused: Bool) {
    sendEvent(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, [
      "kind": "profileCheck", "providerId": spec.providerId, "uuid": spec.uuid,
      "switchSeq": spec.switchSeq, "viewInstanceId": spec.viewInstanceId, "paused": paused
    ])
  }

  func emitSessionLoggedOut(spec: MobileAccountSessionSpec) {
    sendEvent(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, [
      "kind": "sessionLoggedOut",
      "providerId": spec.providerId,
      "uuid": spec.uuid,
      "switchSeq": spec.switchSeq,
      "viewInstanceId": spec.viewInstanceId,
    ])
  }

  func emitSessionFailed(spec: MobileAccountSessionSpec, reason: String) {
    sendEvent(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, [
      "kind": "sessionFailed",
      "switchSeq": spec.switchSeq,
      "viewInstanceId": spec.viewInstanceId,
      "reason": reason,
    ])
  }

  func emitAppForegrounded() {
    lock.lock()
    let ch = eventChannel
    lock.unlock()
    ch?.send(.dictionary([
      "kind": "appForegrounded",
    ]))
  }

  func emitExternalAuthUnavailable(spec: MobileAccountSessionSpec, reason: String, url: String? = nil) {
    var payload: JsonObject = [
      "kind": "externalAuthUnavailable",
      "switchSeq": spec.switchSeq,
      "viewInstanceId": spec.viewInstanceId,
      "reason": reason,
    ]
    if let url = url, !url.isEmpty {
      payload["url"] = url
    }
    sendEvent(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, payload)
  }

  func emitActivityClosed(spec: MobileAccountSessionSpec) {
    lock.lock()
    if latestSwitchSeq == spec.switchSeq && activeSpec?.viewInstanceId == spec.viewInstanceId {
      activeSpec = nil
    }
    let ch = latestSwitchSeq == spec.switchSeq ? eventChannel : nil
    lock.unlock()
    ch?.send(.dictionary([
      "kind": "activityClosed",
      "switchSeq": spec.switchSeq,
      "viewInstanceId": spec.viewInstanceId,
    ]))
  }

  func emitDesktopActionRequested(
    spec: MobileAccountSessionSpec,
    requestId: String,
    rawJson: String,
    approvedByUser: Bool
  ) {
    sendEvent(switchSeq: spec.switchSeq, viewInstanceId: spec.viewInstanceId, [
      "kind": "desktopActionRequested",
      "switchSeq": spec.switchSeq,
      "viewInstanceId": spec.viewInstanceId,
      "requestId": requestId,
      "rawJson": rawJson,
      "approvedByUser": approvedByUser,
    ])
  }
}

// One short-lived detached view. Never retain a controller, timer, bridge
// receiver, popup, or an unverified login page across presentations.
@MainActor
final class MuseWarmPage: NSObject, WKHTTPCookieStoreObserver, WKNavigationDelegate {
  static let shared = MuseWarmPage()
  private var slot: (view: WKWebView, spec: MobileAccountSessionSpec, until: TimeInterval)?
  private var expiry: Timer?

  private override init() {
    super.init()
    for name in [UIApplication.didReceiveMemoryWarningNotification,
                 UIApplication.didEnterBackgroundNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(releasePage(_:)), name: name, object: nil)
    }
  }

  @objc private func releasePage(_ note: Notification) { discard() }

  func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
    if slot?.view.configuration.websiteDataStore.httpCookieStore === cookieStore { discard() }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if slot?.view === webView { discard() }
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    decisionHandler(.cancel)
    if slot?.view === webView { discard() }
  }

  private func detach() {
    expiry?.invalidate()
    expiry = nil
    slot?.view.configuration.websiteDataStore.httpCookieStore.remove(self)
    slot?.view.navigationDelegate = nil
    slot = nil
  }

  func discard(_ uuid: String? = nil) {
    guard let held = slot, uuid == nil || held.spec.uuid == uuid?.lowercased() else { return }
    detach()
    held.view.stopLoading()
    held.view.removeFromSuperview()
  }

  func park(_ view: WKWebView, spec: MobileAccountSessionSpec) {
    discard()
    view.endEditing(true)
    view.removeFromSuperview()
    view.uiDelegate = nil
    view.navigationDelegate = self
    let bridge = view.configuration.userContentController
    bridge.removeAllScriptMessageHandlers()
    view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
    slot = (view, spec, ProcessInfo.processInfo.systemUptime + 90)
    view.configuration.websiteDataStore.httpCookieStore.add(self)
    expiry = Timer.scheduledTimer(timeInterval: 90, target: self,
      selector: #selector(expired(_:)), userInfo: nil, repeats: false)
  }

  @objc private func expired(_ timer: Timer) { if expiry === timer { discard() } }

  func take(_ spec: MobileAccountSessionSpec) -> WKWebView? {
    guard let held = slot else { return nil }
    let old = held.spec
    guard #available(iOS 17.0, *), spec.providerId == "muse", old.uuid == spec.uuid,
          old.proxyUrl == spec.proxyUrl, old.allowedHosts == spec.allowedHosts,
          old.timezone == spec.timezone, old.timezoneInitScript == spec.timezoneInitScript,
          old.desktopBridgeScript == spec.desktopBridgeScript, old.autoAlias == spec.autoAlias,
          old.expectedEmail == spec.expectedEmail, old.entryUrl == spec.entryUrl,
          ProcessInfo.processInfo.systemUptime < held.until, !held.view.isLoading,
          held.view.configuration.websiteDataStore.identifier == UUID(uuidString: spec.uuid),
          let url = held.view.url, url.scheme == "https",
          ["muse.ai", "www.muse.ai"].contains(url.host?.lowercased() ?? ""),
          AccountSessionCoordinator.shared.hostMatchesAllowed(url, allowedHosts: spec.allowedHosts),
          AccountSessionCoordinator.shared.mayReadProfile(spec.uuid),
          AccountSessionCoordinator.shared.isCurrent(spec.switchSeq, spec.viewInstanceId)
    else { discard(); return nil }
    detach()
    return held.view
  }
}

final class AccountWebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  private var currentSpec: MobileAccountSessionSpec
  private var committedSent = false
  private var consecutiveLoggedOutCount = 0
  private var probeTimer: Timer?
  private var securityPaused = false
  private var confirmedEmail: String?
  private var detectedDisplayAlias: String?
  private var loginHint: (email: String, time: TimeInterval)?
  private var profileHint: String?
  private var museViewport: CGSize?
  private static let museKeyboardScript = #"""
(() => {
  if (location.protocol !== 'https:' || !['www.muse.ai','muse.ai'].includes(location.hostname)) return;
  const vv = window.visualViewport;
  if (!vv) return;
  let nativeHeight = 0, raf = 0, timer = 0, original = [];
  function restore() {
    for (const [el, prop, value, priority] of original.reverse()) {
      if (value) el.style.setProperty(prop,value,priority);
      else el.style.removeProperty(prop);
    }
    original = [];
  }
  function set(el, prop, value) {
    original.push([el,prop,el.style.getPropertyValue(prop),el.style.getPropertyPriority(prop)]);
    el.style.setProperty(prop,value,'important');
  }
  const fields='textarea,input:not([type]),input[type=text],input[type=search],[contenteditable]:not([contenteditable="false"]),[role="textbox"]';
  const actions='button,a,[role="tab"],[role="button"],input[type="file"],[tabindex="0"],svg';
  let previous = null, observing = null;
  const resize = new ResizeObserver(update);
  // Optional reordering while the keyboard is CLOSED. The typing path below
  // is independent of both this heuristic and the number of navigation tabs.
  function findTabs(width,bottom) {
    for (const item of document.querySelectorAll('nav,[role=navigation],[role=tablist],button,[role=tab],[role=button],svg,img')) {
      const first=item.getBoundingClientRect();
      if (!first.width || first.bottom<bottom-190 || first.top>Math.max(bottom,innerHeight)) continue;
      for (let bar=item;bar && bar!==document.body;bar=bar.parentElement) {
        const r=bar.getBoundingClientRect();
        if (r.height>135) break;
        if (r.width<width*.76 || r.height<28 || bar.querySelector(fields)) continue;
        // Cluster by icon centres. A tab can be a div, an SVG, or a nested button.
        const icons=Array.from(bar.querySelectorAll(actions+',img'))
          .map(el=>el.getBoundingClientRect()).filter(box=>box.width>10 && box.width<width*.24 && box.height>10);
        const centres=[];
        for(const box of icons){
          const x=box.left+box.width/2;
          if(!centres.some(c=>Math.abs(c-x)<18)) centres.push(x);
        }
        if(centres.length===6 && Math.max(...centres)-Math.min(...centres)>width*.68 &&
           Math.max(...icons.map(b=>b.top+b.height/2))-Math.min(...icons.map(b=>b.top+b.height/2))<22)
          return bar;
      }
    }
    return null;
  }
  function restingLayout(width,bottom) {
    const bar=findTabs(width,bottom);
    if(!bar) return;
    const b=bar.getBoundingClientRect();
    for (const field of document.querySelectorAll(fields)) {
      if (field.closest('dialog,[role="dialog"],[role="search"],[aria-modal="true"]')) continue;
      const f=field.getBoundingClientRect();
      if(f.width<60 || f.height<10 || f.bottom<bottom-215) continue;
      for(let dock=field.parentElement;dock && dock!==document.body;dock=dock.parentElement){
        const d=dock.getBoundingClientRect();
        if(d.height>155 || dock.contains(bar)) break;
        if(d.width<width*.72 || d.height<30 || d.bottom-f.bottom>44 ||
           dock.querySelectorAll(actions).length<2 || b.bottom<d.top) continue;
        const target=bottom-Math.max(6,Math.min(40,bottom-Math.max(b.bottom,d.bottom)));
        const tabEnd=target-d.height-5;
        if(tabEnd-b.height<Math.min(b.top,d.top)-60) return;
        for(const [el,dy] of [[bar,tabEnd-b.bottom],[dock,target-d.bottom]]){
          if(getComputedStyle(el).translate!=='none'){restore();return}
          set(el,'transition','none');set(el,'translate','0 '+Math.round(dy)+'px');
        }
        const newField=field.getBoundingClientRect(), newTab=bar.getBoundingClientRect();
        const hit=document.elementFromPoint(newField.left+newField.width/2,newField.top+newField.height/2);
        const tabHit=document.elementFromPoint(newTab.left+newTab.width*.25,newTab.top+newTab.height/2);
        if (!hit || !dock.contains(hit) || !tabHit || !bar.contains(tabHit) ||
            newTab.bottom>dock.getBoundingClientRect().top || newField.bottom>bottom) restore();
        return;
      }
    }
  }
  const exclude='dialog,[aria-modal="true"],[role="dialog"],[role="search"],[type="search"],[type="password"],[type="email"],[autocomplete="one-time-code"]';
  const parent = node => node.parentElement || node.getRootNode().host;
  const box = el => el.getBoundingClientRect();
  function editor(bottom, unit) {
    let node=document.activeElement;
    while(node?.shadowRoot?.activeElement) node=node.shadowRoot.activeElement;
    if (!node || node===document.body || node===document.documentElement) {
      // Send can temporarily replace the focused element. Never transfer the
      // keyboard adjustment to a different form just because it has focus.
      if (previous?.isConnected) return previous;
      if (!nativeHeight) return null;
      const candidates=Array.from(document.querySelectorAll(fields)).filter(el=>{
        const r=box(el);
        return r.width>0 && r.height>0 && r.bottom>=bottom-180*unit &&
          !el.closest(exclude) && !el.closest('form')?.querySelector('input[type=password]');
      });
      return candidates.length===1 ? candidates[0] : null;
    }
    if (node.closest(exclude) || node.closest('form')?.querySelector('input[type=password]')) return null;
    if (node.matches(fields) || node.isContentEditable) return node;
    return node.closest(fields) || node.querySelector(fields) ||
      (previous?.isConnected && observing?.contains(node) ? previous : null);
  }

  // Follow the focused row, even for a Lexical editor, div-only controls
  // or a single fixed footer shared by the editor and the navigation strip.
  // Do not count icons, inspect text, reparent nodes or emulate user input.
  function rowFor(field,width,bottom,unit) {
    let f=box(field);
    let wrapper=null, band=null;
    for(let el=field;el && el!==document.body && el!==document.documentElement;el=parent(el)) {
      const r=box(el);
      if (!r.height || !r.width) continue;
      if (el.matches(exclude)) return null;
      if ((!f.height || !f.width) && r.height>=12*unit) f=r;
      if (r.width < width*.68) continue;
      if (r.height > Math.max(255*unit,f.height+144*unit)) break;
      if (r.height>=32*unit && r.height<=Math.max(100*unit,f.height+55*unit) &&
          r.bottom-f.bottom<=36*unit && r.bottom>=f.bottom-2*unit) {
        if (!wrapper || (r.width>box(wrapper).width+width*.07 && r.height<=box(wrapper).height+36*unit)) wrapper=el;
      }
      if (!band && r.height>=38*unit) band=el;
    }
    const row=wrapper || band;
    if (!f.height || f.height>Math.max(220*unit,(bottom-vv.offsetTop)*.72)) return null;
    if (!row || row===field) {
      const split=splitRow(field,f,width,bottom,unit);
      if (split || !row) return split;
    }
    const r=box(row);
    // A shared footer can include 80–110 points of navigation and safe area.
    const edge=wrapper ? r.bottom : Math.min(r.bottom, f.bottom+Math.max(0,(58*unit-f.height)/2));
    if (edge<bottom-210*unit || f.bottom<vv.offsetTop+45*unit ||
        edge>bottom+Math.max(520*unit,innerHeight*.72)) return null;
    return {row,edge};
  }

  // Some responsive layouts put the field and both controls in separate
  // grid cells under a full-height page. Find peers on the same horizontal
  // line, using hit locations rather than selectors or generated class names.
  function splitRow(field,f,width,bottom,unit) {
    if (f.width<width*.3 || f.bottom<bottom-190*unit || f.bottom>bottom+40*unit ||
        f.top<vv.offsetTop+36*unit || f.width>=width*.93) return null;
    // Multiline composers commonly bottom-align the two side buttons rather
    // than centering them on the entire field. Preserve their original offsets.
    const center=f.top+f.height/2;
    const controlY=f.height>64*unit ? f.bottom-22*unit : center;
    const seen=new Set([field]);
    for (const x of [vv.offsetLeft+width*.09, vv.offsetLeft+width*.91]) {
      let peer;
      for (const y of controlY===center ? [center] : [controlY,center]) {
        for (const el of document.elementsFromPoint(x,y)) {
          if (el===document.body || el===document.documentElement || el.closest(exclude) || field.contains(el)) continue;
          const r=box(el);
          if (r.height>=14*unit && r.height<=Math.max(86*unit,f.height+48*unit) &&
              r.width>10*unit && r.width<width*.3 && Math.abs(r.top+r.height/2-y)<22*unit) peer=el;
        }
        if (peer) {seen.add(peer);break}
      }
    }
    const parts=Array.from(seen).filter(el=>![...seen].some(other=>el!==other && other.contains(el)));
    const row=parts.find(el=>el.contains(field));
    if (!row || parts.length<2) return null;
    const edge=Math.max(center+29*unit,...parts.map(el=>box(el).bottom));
    return {row,edge,peers:parts.filter(el=>el!==row)};
  }

  function coverTabs(row,edge,bottom,width,unit) {
    // Find the independent strip occupying the space BELOW the composer.
    // Hit testing is bounded by the gap, independent of the chat length.
    const bars=new Set();
    const first=Math.max(vv.offsetTop,Math.min(edge-12*unit,bottom-36*unit));
    for(let y=bottom-6*unit; y>=first; y-=17*unit) {
      for(const pct of [.09,.5,.91]) {
        const left=vv.offsetLeft+width*pct;
        for(let el of document.elementsFromPoint(left,y)) {
          if (el===document.body || el===document.documentElement || el.contains(row) ||
              row.contains(el) || el.closest(exclude)) continue;
          const r=box(el);
          if (r.width<width*.7 || r.height<18*unit || r.height>165*unit ||
              r.top<edge-28*unit || r.bottom<edge-3*unit || el.querySelector(fields)) continue;
          bars.add(el);
        }
      }
    }
    for (const bar of bars) {
      set(bar,'visibility','hidden'); set(bar,'pointer-events','none');
    }
  }

  function dockEditor(field,width,bottom,unit) {
    const found=rowFor(field,width,bottom,unit);
    if (!found) return;
    const {row,edge,peers=[]}=found;
    previous=field;
    if (observing!==row) {resize.disconnect();resize.observe(row);observing=row}
    const delta=bottom-7*unit-edge;
    if (Math.abs(delta)<unit) return;
    if (bottom-edge > 12*unit) coverTabs(row,edge,bottom,width,unit);
    let mover=row;
    const r=box(row);
    // A clipped footer must move as a unit. Its navigation then falls outside
    // the native viewport; never unclip the message scroller or the page.
    for (let el=parent(row);el && el!==document.body && el!==document.documentElement;el=parent(el)) {
      const a=box(el);
      if (!a.height || !a.width) continue;
      const style=getComputedStyle(el);
      if (a.top<r.top-44*unit || a.height>r.height+155*unit) break;
      if (a.bottom<bottom-6*unit && (style.overflowY!=='visible' ||
          /paint|strict|content/.test(style.contain) || style.clipPath!=='none')) mover=el;
    }
    const shift = (el,offset) => {
      const before=box(el).bottom;
      const style=getComputedStyle(el);
      const transform=style.transform;
      set(el,'transition','none');
      if (style.position==='static') set(el,'position','relative');
      set(el,'z-index','1000');
      const apply=style.translate==='none' && CSS.supports('translate','0 1px')
        ? n=>set(el,'translate','0 '+n+'px')
        : n=>set(el,'transform','translateY('+n+'px) '+(transform==='none'?'':transform));
      apply(offset);
      // Correct for scaled ancestor transforms once, without feedback loops.
      const actual=box(el).bottom-before;
      if (Math.abs(actual)>1 && Math.abs(actual-offset)>unit) apply(offset*offset/actual);
    };
    shift(mover,delta);
    for (const peer of peers) if (!mover.contains(peer)) shift(peer,delta);
    const now=box(field);
    const x=now.left+now.width/2, y=now.top+now.height/2;
    const hit=document.elementFromPoint(x,y);
    if (hit?.closest(exclude) && !row.contains(hit)) {restore();return}
    // If a tall clipping ancestor blocks the translated row, use a fixed
    // position in place. Preserve original editor events, focus and IME.
    if (Math.abs(box(row).bottom-r.bottom-delta)>2*unit ||
        (hit && !row.contains(hit) && !field.getRootNode().host)) {
      restore();
      if (bottom-edge > 12*unit) coverTabs(row,edge,bottom,width,unit);
      for (const peer of peers) shift(peer,delta);
      set(row,'transition','none');set(row,'position','fixed');
      set(row,'margin','0');set(row,'box-sizing','border-box');
      set(row,'z-index','1000');set(row,'width',r.width+'px');
      set(row,'left',r.left+'px');set(row,'right','auto');
      set(row,'top',r.top+delta+'px');set(row,'bottom','auto');
      const moved=box(row);
      set(row,'left',(2*r.left-moved.left)+'px');
      set(row,'top',(r.top+delta+r.bottom+delta-moved.bottom)+'px');
      const check=box(field);
      const target=document.elementFromPoint(check.left+check.width/2,check.top+check.height/2);
      if (Math.abs(box(row).bottom-r.bottom-delta)>3*unit ||
          (target && !row.contains(target) && !field.getRootNode().host)) restore();
    }
  }

  let nativeWidth=0;
  function sync() {
    raf=0;
    restore();
    const width=vv.width;
    // UIKit reports points. visualViewport reports CSS px and can be panned
    // or zoomed. The native height already excludes the keyboard.
    const unit=nativeWidth>0 ? width/nativeWidth : 1;
    const height=nativeHeight>0 ? nativeHeight*unit : vv.height;
    const bottom=vv.offsetTop+height;
    const typing=nativeHeight>0 || innerHeight-vv.height>100*unit;
    if ((nativeWidth || width)>600 || height<125*unit || unit<=0 || vv.scale>1.5) {
      previous=null;resize.disconnect();observing=null;return;
    }
    if (!typing) {
      previous=null;resize.disconnect();observing=null;
      if(vv.scale<=1.02 && width<=600) restingLayout(width,bottom);
      return;
    }
    const field=editor(bottom,unit);
    if (!field) {previous=null;resize.disconnect();observing=null;return}
    dockEditor(field,width,bottom,unit);
  }
  function update() {
    if (!raf) raf=requestAnimationFrame(sync);
    clearTimeout(timer);
    timer=setTimeout(()=>{if(!raf) raf=requestAnimationFrame(sync)},310);
  }
  // Streaming a response can mutate the transcript for every token. Only
  // remeasure if the editor/footer itself changes, not the whole transcript.
  let composing=false;
  const changes = new MutationObserver(records=>{
    if (composing && previous?.isConnected) return;
    if ((previous && !previous.isConnected) || records.some(rec=>
        observing?.contains(rec.target) || Array.from(rec.addedNodes).some(el=>
          el.nodeType===1 && (el.matches(fields) || el.querySelector(fields) ||
          (nativeHeight && (el.matches('nav,[role=tablist]') || rec.target===observing?.parentElement)))))) update();
  });
  changes.observe(document.documentElement,{childList:true,subtree:true});
  window.yeeMuseKeyboard = (height,width=0) => {
    nativeHeight=Math.max(0,height); nativeWidth=width; update();
  };
  vv.addEventListener('resize',update);
  vv.addEventListener('scroll',update);
  document.addEventListener('compositionstart',()=>{composing=true},true);
  document.addEventListener('compositionend',()=>{composing=false;update()},true);
  document.addEventListener('input',event=>{if (!event.isComposing && !composing) update()},true);
  for(const event of ['focusin','focusout']) document.addEventListener(event,()=>{composing=false;update()},true);
  for(const event of ['resize','pageshow','orientationchange']) window.addEventListener(event,update);
  document.addEventListener('transitionend',event=>{
    if (nativeHeight && observing && event.target.contains(observing)) update();
  },true);
  window.addEventListener('pagehide',()=>{
    composing=false;
    cancelAnimationFrame(raf);raf=0;clearTimeout(timer);
    nativeHeight=nativeWidth=0;resize.disconnect();observing=null;previous=null;restore();
  });
  update();
})();
"""#
  private static let hintWorld = WKContentWorld.world(name: "YeeAgent.MuseLabel")

  private func installLoginLabel(_ controller: WKUserContentController, inject: Bool = true) {
    guard currentSpec.providerId == "muse", currentSpec.autoAlias else { return }
    controller.removeScriptMessageHandler(forName: "museLabel", contentWorld: Self.hintWorld)
    controller.add(WeakScriptMessageProxy(self), contentWorld: Self.hintWorld, name: "museLabel")
    guard inject else { return }
    controller.addUserScript(WKUserScript(source: Self.loginLabelScript, injectionTime: .atDocumentStart,
      forMainFrameOnly: true, in: Self.hintWorld))
  }

  func isActiveProfileView(_ webView: WKWebView) -> Bool { ownsView(webView) && !securityPaused }

  private func ownsView(_ webView: WKWebView?, spec: MobileAccountSessionSpec? = nil) -> Bool {
    guard let webView else { return false }
    let identity = spec ?? currentSpec
    guard ProfileSafety.matches(uuid: identity.uuid, sequence: identity.switchSeq, view: identity.viewInstanceId,
                                currentUuid: currentSpec.uuid, currentSequence: currentSpec.switchSeq, currentView: currentSpec.viewInstanceId),
          AccountSessionCoordinator.shared.isCurrent(identity.switchSeq, identity.viewInstanceId),
          webView === mainWebView || webView === popupWebView else { return false }
    if #available(iOS 17.0, *) {
      return webView.configuration.websiteDataStore.identifier == UUID(uuidString: identity.uuid)
    }
    return true
  }

  private func pauseForSafety(_ reason: String) {
    guard !securityPaused else { return }
    securityPaused = true
    let spec = currentSpec
    AccountSessionCoordinator.shared.markProfilePaused(spec.uuid)
    AccountSessionCoordinator.shared.emitProfileCheck(spec, paused: true)
    spinner.stopAnimating()
    // Restriction or identity uncertainty is not proof of logout. Keep the last known auth state.
    let alert = UIAlertController(title: AccountSessionLanguage.text("自动检查暂停", "Automatic checks paused"),
      message: reason, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: AccountSessionLanguage.text("返回账号列表", "Return to accounts"), style: .cancel) { [weak self] _ in
      guard let self, self.currentSpec.switchSeq == spec.switchSeq,
            self.currentSpec.viewInstanceId == spec.viewInstanceId else { return }
      AccountSessionCoordinator.shared.emitActivityClosed(spec: spec)
      self.closeFromManager()
    })
    alert.addAction(UIAlertAction(title: AccountSessionLanguage.text("我会手动检查", "Inspect manually"), style: .default))
    if presentedViewController == nil, viewIfLoaded?.window != nil { present(alert, animated: true) }
    titleLabel.text = AccountSessionLanguage.text("⚠ 自动检查暂停 · ", "⚠ Checks paused · ") + (detectedDisplayAlias ?? spec.alias)
  }
  private var staleResetDone = false
  private var hasConfirmedAuth = false
  private var lastProcessTerminateReloadAt: TimeInterval = 0

  private let headerView = UIView()
  private let backButton = UIButton(type: .system)
  private let titleLabel = UILabel()
  private let reloadButton = UIButton(type: .system)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let contentContainer = UIView()

  private let popupContainer = UIView()
  private let popupHeader = UIView()
  private let popupDomainLabel = UILabel()
  private let popupCloseButton = UIButton(type: .system)
  private let popupWebSlot = UIView()

  private var mainWebView: WKWebView?
  private var popupWebView: WKWebView?
  private var popupCommitted = false
  private var popupTrusted = false
  private var popupPublicGET = false
  private var mainPublicGET = false
  private var popupConnectorHost: String?
  private var mainConnectorHost: String?
  private var pendingDismiss = false
  private var activeDownloads: [ObjectIdentifier: (download: AnyObject, file: URL?, hintName: String?, mimeType: String?)] = [:]
  private var jsDownloadSessions: [String: (fileUrl: URL, handle: FileHandle, filename: String, mimeType: String, totalBytes: Int64)] = [:]
  private let jsDownloadLock = NSLock()

  private static let maxJsDownloadBytes: Int64 = 256 * 1024 * 1024

  private static let downloadBridgeScript = #"""
(() => {
  try {
    if (window.__maamIosDownloadInstalled) return;
    window.__maamIosDownloadInstalled = true;
    const objectUrls = new Map();
    const recent = new Map();
    const createObjectURL = URL.createObjectURL.bind(URL);
    const revokeObjectURL = URL.revokeObjectURL.bind(URL);
    URL.createObjectURL = (obj) => {
      const url = createObjectURL(obj);
      if (obj instanceof Blob && obj.size <= 67108864) {
        if (objectUrls.size >= 32) {
          const oldest = objectUrls.keys().next().value;
          if (oldest) objectUrls.delete(oldest);
        }
        objectUrls.set(url, obj);
      }
      return url;
    };
    URL.revokeObjectURL = (url) => {
      const key = String(url);
      if (objectUrls.has(key)) {
        setTimeout(() => {
          objectUrls.delete(key);
          try { revokeObjectURL(key); } catch (_) {}
        }, 15000);
        return;
      }
      return revokeObjectURL(url);
    };
    const shouldSkipDup = (key) => {
      const now = Date.now();
      const prev = recent.get(key) || 0;
      if (now - prev < 1500) return true;
      recent.set(key, now);
      setTimeout(() => {
        if (recent.get(key) === now) recent.delete(key);
      }, 2000);
      return false;
    };
    const post = (payload) => {
      const handler = window.webkit?.messageHandlers?.maamDownload;
      if (!handler) return false;
      handler.postMessage(payload);
      return true;
    };
    const sendBlob = (blobUrl, hintName) => {
      if (!window.webkit?.messageHandlers?.maamDownload) return false;
      const token = 'dl_' + Date.now() + '_' + Math.random().toString(36).slice(2);
      (async () => {
        try {
          let blob = objectUrls.get(blobUrl);
          if (!blob) {
            const res = await fetch(blobUrl);
            if (!res.ok) throw new Error('HTTP ' + res.status);
            blob = await res.blob();
          }
          if (blob.size > 268435456) throw new Error('File exceeds 256MB limit');
          post({ action: 'begin', token, filename: hintName || '', mimeType: blob.type || '' });
          const chunkSize = 384 * 1024;
          let offset = 0;
          while (offset < blob.size) {
            const buf = await blob.slice(offset, offset + chunkSize).arrayBuffer();
            const bytes = new Uint8Array(buf);
            let binary = '';
            const step = 0x8000;
            for (let i = 0; i < bytes.length; i += step) {
              binary += String.fromCharCode.apply(null, bytes.subarray(i, i + step));
            }
            post({ action: 'chunk', token, data: btoa(binary) });
            offset += chunkSize;
          }
          post({ action: 'finish', token });
        } catch (e) {
          post({ action: 'fail', token, reason: (e && e.message) ? String(e.message) : 'Failed to read blob' });
        }
      })();
      return true;
    };
    const handleAnchor = (link) => {
      const url = link?.href;
      if (!url) return false;
      const hasDownload = link.hasAttribute('download');
      const isBlob = url.startsWith('blob:');
      const isData = url.startsWith('data:');
      if (!hasDownload && !isBlob && !isData) return false;
      const name = link.download || '';
      if (isBlob) {
        if (shouldSkipDup(url)) return true;
        return sendBlob(url, name);
      }
      if (isData || url.startsWith('https://') || url.startsWith('http://')) {
        if (shouldSkipDup(url)) return true;
        return post({ action: 'url', url, filename: name });
      }
      return false;
    };
    const origClick = HTMLAnchorElement.prototype.click;
    HTMLAnchorElement.prototype.click = function () {
      if (handleAnchor(this)) return;
      return origClick.call(this);
    };
    document.addEventListener('click', (event) => {
      const path = typeof event.composedPath === 'function' ? event.composedPath() : null;
      let link = path ? path.find((el) => el instanceof HTMLAnchorElement && el.hasAttribute('href')) : null;
      if (!link) link = event.target?.closest?.('a[href]');
      if (link instanceof HTMLAnchorElement && handleAnchor(link)) {
        event.preventDefault();
        event.stopPropagation();
      }
    }, true);
  } catch (_) {}
})();
"""#

  var currentMainWebView: WKWebView? { mainWebView }

  func applyUpdatedProxyUrl(_ proxyUrl: String?) {
    guard #available(iOS 17.0, *) else { return }
    let normalized = proxyUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
    let nextVal = (normalized?.isEmpty == false) ? normalized : nil
    let prevVal = currentSpec.proxyUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanPrev = (prevVal?.isEmpty == false) ? prevVal : nil
    if nextVal == cleanPrev {
      return
    }
    let old = currentSpec
    currentSpec = MobileAccountSessionSpec(
      providerId: old.providerId,
      providerName: old.providerName,
      uuid: old.uuid,
      alias: old.alias,
      autoAlias: old.autoAlias,
      expectedEmail: old.expectedEmail,
      entryUrl: old.entryUrl,
      allowedHosts: old.allowedHosts,
      proxyUrl: nextVal,
      timezone: old.timezone,
      timezoneInitScript: old.timezoneInitScript,
      switchSeq: old.switchSeq,
      viewInstanceId: old.viewInstanceId,
      isColdStart: old.isColdStart,
      desktopBridgeScript: old.desktopBridgeScript
    )
    guard let wv = mainWebView else { return }
    if let raw = nextVal, let cfg = Self.buildHttpConnectProxyConfig(raw: raw) {
      wv.configuration.websiteDataStore.proxyConfigurations = [cfg]
    } else if nextVal == nil {
      wv.configuration.websiteDataStore.proxyConfigurations = []
    }
    let curUrl = wv.url?.absoluteString ?? ""
    if (curUrl.isEmpty || curUrl == "about:blank"), let entry = URL(string: currentSpec.entryUrl) {
      wv.load(URLRequest(url: entry))
    }
  }

  private static var safariUserAgent: String {
    if UIDevice.current.userInterfaceIdiom == .pad {
      return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"
    }
    return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
  }

  init(initialSpec: MobileAccountSessionSpec) {
    self.currentSpec = initialSpec
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    setupUI()
    for edge: UIRectEdge in [.left, .right] {
      let gesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeBack(_:)))
      gesture.edges = edge
      gesture.maximumNumberOfTouches = 1
      view.addGestureRecognizer(gesture)
    }
    for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardDidChangeFrameNotification, UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(museKeyboard(_:)), name: name, object: nil)
    }
    if currentSpec.providerId == "muse" {
      let initial = currentSpec
      titleLabel.text = AccountSessionLanguage.localizeTitle("\(initial.providerName) · \(initial.alias)")
      spinner.startAnimating()
      // Allow the native transition to start before constructing WebKit.
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.mainWebView == nil,
              AccountSessionCoordinator.shared.isCurrent(initial.switchSeq, initial.viewInstanceId) else { return }
        self.bindSessionSpec(initial)
      }
    } else {
      bindSessionSpec(currentSpec)
    }
  }

  // Give the actual WebKit viewport the available screen area. The bridge
  // receives the remaining height, never a second inset to subtract in CSS.
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if #available(iOS 17.0, *) { syncMuseViewport() }
  }

  @available(iOS 17.0, *)
  private func syncMuseViewport(force: Bool = false) {
    guard currentSpec.providerId == "muse", let web = mainWebView, web.window != nil else { return }
    let guide = view.keyboardLayoutGuide.layoutFrame
    let visible = guide.width >= view.bounds.width * 0.9 && guide.height > 70 &&
      guide.maxY >= view.bounds.maxY - 1
    let top = web.convert(CGPoint(x: guide.midX, y: guide.minY), from: view).y
    publishMuseViewport(web, height: visible ? top - web.bounds.minY : 0, force: force)
  }

  private func publishMuseViewport(_ web: WKWebView, height: CGFloat, force: Bool = false) {
    guard web.bounds.width > 0, web.bounds.height > 0, ownsView(web),
          height <= 0 || (popupContainer.isHidden && !securityPaused && mainConnectorHost == nil) else { return }
    let size = CGSize(width: web.bounds.width, height: max(0, height))
    guard force || museViewport != size else { return }
    museViewport = size
    web.evaluateJavaScript("window.yeeMuseKeyboard?.(\(size.height),\(size.width))",
                           in: nil, in: Self.hintWorld, completionHandler: nil)
  }

  @objc private func museKeyboard(_ note: Notification) {
    guard currentSpec.providerId == "muse", let web = mainWebView,
          let window = web.window, popupContainer.isHidden else { return }
    if note.name == UIResponder.keyboardWillHideNotification || note.name == UIResponder.keyboardDidHideNotification {
      publishMuseViewport(web, height: 0, force: true)
      return
    }
    // Also handle iOS 14–16 and keyboards whose input/accessory height
    // changes without the web view receiving a visualViewport resize.
    guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
    let rect = window.screen.coordinateSpace.convert(frame, to: web)
    let docked = rect.width >= web.bounds.width * 0.9 && rect.height > 70 &&
      frame.maxY >= window.screen.bounds.maxY - 1 && frame.minY < window.screen.bounds.maxY
    publishMuseViewport(web, height: docked ? rect.minY - web.bounds.minY : 0, force: true)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if #available(iOS 17.0, *) { syncMuseViewport(force: true) }
    if pendingDismiss {
      pendingDismiss = false
      if presentingViewController != nil {
        dismiss(animated: true)
      }
    }
  }

  deinit {
    let timer = probeTimer
    let wv = mainWebView
    let pendingDownloads = Array(activeDownloads.values)
    activeDownloads.removeAll()
    jsDownloadLock.lock()
    let jsEntries = Array(jsDownloadSessions.values)
    jsDownloadSessions.removeAll()
    jsDownloadLock.unlock()
    for s in jsEntries {
      try? s.handle.close()
      try? FileManager.default.removeItem(at: s.fileUrl.deletingLastPathComponent())
    }
    let cleanup = {
      timer?.invalidate()
      wv?.configuration.userContentController.removeScriptMessageHandler(forName: "diehaoDesktop")
      wv?.configuration.userContentController.removeScriptMessageHandler(forName: "maamDownload")
      wv?.configuration.userContentController.removeScriptMessageHandler(forName: "museLabel", contentWorld: Self.hintWorld)
      for entry in pendingDownloads {
        if #available(iOS 14.5, *), let wk = entry.download as? WKDownload {
          wk.delegate = nil
          wk.cancel(nil)
        }
        if let file = entry.file {
          try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
      }
    }
    if Thread.isMainThread {
      cleanup()
    } else {
      DispatchQueue.main.async(execute: cleanup)
    }
    AccountSessionCoordinator.shared.detachController(self)
  }

  private func dismissSafely() {
    if isBeingPresented || presentingViewController == nil {
      pendingDismiss = true
    } else {
      dismiss(animated: true)
    }
  }

  private func cancelAllDownloads() {
    let entries = activeDownloads.values
    activeDownloads.removeAll()
    for entry in entries {
      if #available(iOS 14.5, *), let wk = entry.download as? WKDownload {
        wk.delegate = nil
        wk.cancel(nil)
      }
      if let file = entry.file {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
      }
    }
    jsDownloadLock.lock()
    let jsEntries = Array(jsDownloadSessions.values)
    jsDownloadSessions.removeAll()
    jsDownloadLock.unlock()
    for entry in jsEntries {
      try? entry.handle.close()
      try? FileManager.default.removeItem(at: entry.fileUrl.deletingLastPathComponent())
    }
  }

  private func setupUI() {
    view.backgroundColor = .systemBackground

    headerView.backgroundColor = .systemBackground
    headerView.tintColor = .label
    headerView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(headerView)

    let separator = UIView()
    separator.backgroundColor = .clear
    separator.translatesAutoresizingMaskIntoConstraints = false
    headerView.addSubview(separator)

    backButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
    backButton.addTarget(self, action: #selector(handleBackTapped), for: .touchUpInside)
    backButton.translatesAutoresizingMaskIntoConstraints = false
    headerView.addSubview(backButton)

    titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    titleLabel.textColor = .label
    titleLabel.textAlignment = .center
    titleLabel.lineBreakMode = .byTruncatingMiddle
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    headerView.addSubview(titleLabel)

    spinner.hidesWhenStopped = true
    spinner.translatesAutoresizingMaskIntoConstraints = false
    headerView.addSubview(spinner)

    reloadButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
    reloadButton.addTarget(self, action: #selector(handleReloadTapped), for: .touchUpInside)
    reloadButton.translatesAutoresizingMaskIntoConstraints = false
    headerView.addSubview(reloadButton)

    contentContainer.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(contentContainer)

    popupContainer.isHidden = true
    popupContainer.backgroundColor = .systemBackground
    popupContainer.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(popupContainer)

    popupHeader.backgroundColor = .systemBackground
    popupHeader.tintColor = .label
    popupHeader.translatesAutoresizingMaskIntoConstraints = false
    popupContainer.addSubview(popupHeader)

    popupDomainLabel.font = .systemFont(ofSize: 13, weight: .medium)
    popupDomainLabel.textColor = .secondaryLabel
    popupDomainLabel.lineBreakMode = .byTruncatingMiddle
    popupDomainLabel.translatesAutoresizingMaskIntoConstraints = false
    popupHeader.addSubview(popupDomainLabel)

    popupCloseButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
    popupCloseButton.addTarget(self, action: #selector(handleClosePopupTapped), for: .touchUpInside)
    popupCloseButton.translatesAutoresizingMaskIntoConstraints = false
    popupHeader.addSubview(popupCloseButton)

    popupWebSlot.translatesAutoresizingMaskIntoConstraints = false
    popupContainer.addSubview(popupWebSlot)

    NSLayoutConstraint.activate([
      headerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      backButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      reloadButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      reloadButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      headerView.heightAnchor.constraint(equalToConstant: 46),

      separator.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
      separator.heightAnchor.constraint(equalToConstant: 0.5),

      backButton.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 12),
      backButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

      reloadButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -12),
      reloadButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

      spinner.trailingAnchor.constraint(equalTo: reloadButton.leadingAnchor, constant: -8),
      spinner.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

      titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: 8),
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -8),
      titleLabel.centerXAnchor.constraint(equalTo: headerView.centerXAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

      contentContainer.topAnchor.constraint(equalTo: headerView.bottomAnchor),
      contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      contentContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      popupContainer.topAnchor.constraint(equalTo: headerView.bottomAnchor),
      popupContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      popupContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      popupContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      popupHeader.topAnchor.constraint(equalTo: popupContainer.topAnchor),
      popupHeader.leadingAnchor.constraint(equalTo: popupContainer.leadingAnchor),
      popupHeader.trailingAnchor.constraint(equalTo: popupContainer.trailingAnchor),
      popupHeader.heightAnchor.constraint(equalToConstant: 46),
      popupCloseButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

      popupDomainLabel.leadingAnchor.constraint(equalTo: popupHeader.leadingAnchor, constant: 12),
      popupDomainLabel.centerYAnchor.constraint(equalTo: popupHeader.centerYAnchor),
      popupDomainLabel.trailingAnchor.constraint(lessThanOrEqualTo: popupCloseButton.leadingAnchor, constant: -12),

      popupCloseButton.trailingAnchor.constraint(equalTo: popupHeader.trailingAnchor, constant: -12),
      popupCloseButton.centerYAnchor.constraint(equalTo: popupHeader.centerYAnchor),

      popupWebSlot.topAnchor.constraint(equalTo: popupHeader.bottomAnchor),
      popupWebSlot.leadingAnchor.constraint(equalTo: popupContainer.leadingAnchor),
      popupWebSlot.trailingAnchor.constraint(equalTo: popupContainer.trailingAnchor),
      popupWebSlot.bottomAnchor.constraint(equalTo: popupContainer.bottomAnchor),
    ])
  }

  func bindSessionSpec(_ spec: MobileAccountSessionSpec) {
    if mainWebView != nil {
      persistLegacyCookiesIfNeeded()
    }
    currentSpec = spec
    securityPaused = !AccountSessionCoordinator.shared.mayReadProfile(spec.uuid)
    confirmedEmail = ProfileSafety.normalizedEmail(spec.expectedEmail)
    AccountSessionCoordinator.shared.emitProfileCheck(spec, paused: securityPaused)
    detectedDisplayAlias = nil
    profileHint = nil
    loginHint = nil
    committedSent = false
    consecutiveLoggedOutCount = 0
    staleResetDone = false
    hasConfirmedAuth = false
    mainConnectorHost = nil
    mainPublicGET = false
    backButton.setTitle(AccountSessionLanguage.text("← 返回", "← Back"), for: .normal)
    reloadButton.setTitle(AccountSessionLanguage.text("刷新", "Refresh"), for: .normal)
    popupCloseButton.setTitle(AccountSessionLanguage.text("关闭弹窗", "Close"), for: .normal)
    titleLabel.text = securityPaused ? AccountSessionLanguage.text("⚠ 自动检查暂停 · ", "⚠ Checks paused · ") + (detectedDisplayAlias ?? spec.alias) : AccountSessionLanguage.localizeTitle("\(spec.providerName) · \(spec.alias)")

    closePopupWebView()
    cancelAllDownloads()
    pendingDismiss = false
    probeTimer?.invalidate()
    mainWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "diehaoDesktop")
    mainWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "maamDownload")
    mainWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "museLabel", contentWorld: Self.hintWorld)
    mainWebView?.stopLoading()
    mainWebView?.navigationDelegate = nil
    mainWebView?.uiDelegate = nil
    mainWebView?.removeFromSuperview()
    mainWebView = nil

    guard let uuid = UUID(uuidString: spec.uuid) else {
      AccountSessionCoordinator.shared.emitSessionFailed(
        spec: spec,
        reason: AccountSessionLanguage.text("iOS 多资料隔离初始化失败", "Failed to initialize iOS isolated profile")
      )
      dismissSafely()
      return
    }

    let dataStore: WKWebsiteDataStore
    if #available(iOS 17.0, *) {
      let persistentStore = ProfileCookieStore.open(uuid, retainSession: spec.providerId == "muse")
      if let proxyRaw = spec.proxyUrl, !proxyRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        guard let proxyCfg = Self.buildHttpConnectProxyConfig(raw: proxyRaw) else {
          AccountSessionCoordinator.shared.emitSessionFailed(
            spec: spec,
            reason: AccountSessionLanguage.text("iOS WebView 无法应用账号代理", "iOS WebView could not apply the account proxy")
          )
          dismissSafely()
          return
        }
        persistentStore.proxyConfigurations = [proxyCfg]
      } else {
        persistentStore.proxyConfigurations = []
      }
      dataStore = persistentStore
    } else {
      if let proxyRaw = spec.proxyUrl, !proxyRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        AccountSessionCoordinator.shared.emitSessionFailed(
          spec: spec,
          reason: AccountSessionLanguage.text("网页账号代理需要 iOS 17 或更新版本", "Web account proxies require iOS 17 or later")
        )
        dismissSafely()
        return
      }
      dataStore = WKWebsiteDataStore.nonPersistent()
    }

    let config = WKWebViewConfiguration()
    config.websiteDataStore = dataStore
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    config.preferences.javaScriptCanOpenWindowsAutomatically = true
    if #available(iOS 14.0, *) {
      config.defaultWebpagePreferences.allowsContentJavaScript = true
      if UIDevice.current.userInterfaceIdiom == .pad {
        config.defaultWebpagePreferences.preferredContentMode = .desktop
      }
    } else {
      config.preferences.javaScriptEnabled = true
    }
    if spec.providerId == "muse" {
      config.userContentController.addUserScript(WKUserScript(source: Self.museKeyboardScript,
        injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.hintWorld))
    }
    installLoginLabel(config.userContentController)
    config.userContentController.add(WeakScriptMessageProxy(self), name: "diehaoDesktop")
    config.userContentController.add(WeakScriptMessageProxy(self), name: "maamDownload")
    config.userContentController.addUserScript(
      WKUserScript(source: Self.hookInitScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    )
    config.userContentController.addUserScript(
      WKUserScript(source: Self.downloadBridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    )
    if let tzScript = spec.timezoneInitScript, !tzScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      config.userContentController.addUserScript(
        WKUserScript(source: tzScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
      )
    }
    if let bridgeScript = spec.desktopBridgeScript, !bridgeScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      config.userContentController.addUserScript(
        WKUserScript(source: bridgeScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
      )
    }

    let cached = MuseWarmPage.shared.take(spec)
    let wv = cached ?? WKWebView(frame: .zero, configuration: config)
    if cached != nil {
      let bridge = wv.configuration.userContentController
      installLoginLabel(bridge, inject: false)
      bridge.add(WeakScriptMessageProxy(self), name: "diehaoDesktop")
      bridge.add(WeakScriptMessageProxy(self), name: "maamDownload")
    }
    wv.navigationDelegate = self
    wv.uiDelegate = self
    wv.allowsBackForwardNavigationGestures = false
    wv.customUserAgent = Self.safariUserAgent
    wv.translatesAutoresizingMaskIntoConstraints = false
    contentContainer.addSubview(wv)
    museViewport = nil
    let bottom: NSLayoutYAxisAnchor
    if #available(iOS 17.0, *), spec.providerId == "muse" {
      // With no keyboard the page still gets the home-indicator area.
      view.keyboardLayoutGuide.usesBottomSafeArea = false
      bottom = view.keyboardLayoutGuide.topAnchor
    } else {
      bottom = contentContainer.bottomAnchor
    }
    NSLayoutConstraint.activate([
      wv.topAnchor.constraint(equalTo: contentContainer.topAnchor),
      wv.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
      wv.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
      wv.bottomAnchor.constraint(equalTo: bottom),
    ])
    mainWebView = wv

    if cached != nil, let current = wv.url {
      committedSent = true
      spinner.stopAnimating()
      wv.setAllMediaPlaybackSuspended(false, completionHandler: nil)
      wv.evaluateJavaScript("window.yeeMuseKeyboard?.(0)", in: nil, in: Self.hintWorld, completionHandler: nil)
      if #available(iOS 17.0, *) { syncMuseViewport(force: true) }
      AccountSessionCoordinator.shared.emitPageCommitVisible(spec: spec, url: current.absoluteString)
      wv.evaluateJavaScript("document.readyState") { [weak self, weak wv] result, error in
        guard let self, let wv, self.ownsView(wv, spec: spec) else { return }
        if error != nil || result as? String == nil {
          if let entry = URL(string: spec.entryUrl) { wv.load(URLRequest(url: entry)) }
        } else { self.runProbeTick() }
      }
    } else if let entryUrl = URL(string: spec.entryUrl) {
      spinner.startAnimating()
      if #available(iOS 17.0, *) {
        // The native persistent store is the only credential source on iOS 17+.
        // Remove the obsolete duplicate; never restore a logged-out cookie.
        do {
          try LegacyCookieVault.shared.purgeProfile(uuid: spec.uuid)
        } catch {
          pauseForSafety(AccountSessionLanguage.text("无法清理旧版 Cookie 备份，请关闭此账号并检查存储权限。", "Could not remove obsolete cookie backup. Close the profile and check storage."))
          return
        }
        wv.load(URLRequest(url: entryUrl))
      } else {
        let savedCookies = LegacyCookieVault.shared.loadCookies(uuid: spec.uuid)
        if savedCookies.isEmpty {
          wv.load(URLRequest(url: entryUrl))
        } else {
          let group = DispatchGroup()
          for cookie in savedCookies {
            group.enter()
            dataStore.httpCookieStore.setCookie(cookie) {
              group.leave()
            }
          }
          group.notify(queue: .main) { [weak self, weak wv] in
            guard let self = self, let wv = wv, self.mainWebView === wv else { return }
            guard AccountSessionCoordinator.shared.isCurrent(spec.switchSeq, spec.viewInstanceId) else { return }
            wv.load(URLRequest(url: entryUrl))
          }
        }
      }
    }

    probeTimer = Timer.scheduledTimer(withTimeInterval: 1.1, repeats: true) { [weak self] _ in
      self?.runProbeTick()
    }
  }

  private func persistLegacyCookiesIfNeeded() {
    if #available(iOS 17.0, *) { return }
    guard let cookieStore = mainWebView?.configuration.websiteDataStore.httpCookieStore else {
      return
    }
    let uuid = currentSpec.uuid
    cookieStore.getAllCookies { cookies in
      if !cookies.isEmpty {
        LegacyCookieVault.shared.saveCookies(uuid: uuid, cookies: cookies)
      }
    }
  }

  func revealCommittedSession(switchSeq: UInt64, viewInstanceId: UInt64, title: String) {
    guard currentSpec.switchSeq == switchSeq, currentSpec.viewInstanceId == viewInstanceId else {
      return
    }
    if !securityPaused {
      titleLabel.text = AccountSessionLanguage.localizeTitle(detectedDisplayAlias.map { "\(currentSpec.providerName) · \($0)" } ?? title)
    }
  }

  func closeFromManager() {
    persistLegacyCookiesIfNeeded()
    probeTimer?.invalidate()
    probeTimer = nil
    closePopupWebView()
    cancelAllDownloads()
    mainWebView?.stopLoading()
    mainWebView?.navigationDelegate = nil
    mainWebView?.uiDelegate = nil
    mainWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "diehaoDesktop")
    mainWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "maamDownload")
    mainWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "museLabel", contentWorld: Self.hintWorld)
    mainWebView?.removeFromSuperview()
    mainWebView = nil
    if presentingViewController != nil {
      dismiss(animated: true)
    }
  }

  private func isDesktopActionReadOnly(tool: String, args: [String: Any]?) -> Bool {
    switch tool.lowercased() {
    case "desktop_ui_tree", "desktop_screenshot", "desktop_browser":
      return true
    case "desktop_file":
      let action = (args?["action"] as? String ?? "read").lowercased()
      return action != "write"
    case "desktop_clipboard":
      let action = (args?["action"] as? String ?? "read").lowercased()
      return action == "read"
    default:
      return false
    }
  }

  private func parseDesktopActionBatch(_ rawJson: String) -> (allReadOnly: Bool, summary: String)? {
    guard let data = rawJson.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
          let parsed = try? JSONSerialization.jsonObject(with: data) else {
      return nil
    }
    let items: [[String: Any]]
    if let arr = parsed as? [[String: Any]] {
      items = arr
    } else if let obj = parsed as? [String: Any] {
      items = [obj]
    } else {
      return nil
    }
    guard !items.isEmpty, items.count <= 6 else { return nil }

    var allReadOnly = true
    var lines: [String] = []
    for item in items {
      let rawTool = (item["tool"] as? String) ?? (item["name"] as? String) ?? ""
      let tool = rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !tool.isEmpty else { return nil }
      let args = (item["args"] as? [String: Any]) ?? (item["arguments"] as? [String: Any])
      if !isDesktopActionReadOnly(tool: tool, args: args) {
        allReadOnly = false
      }
      let target = ((item["target"] as? String) ?? (item["device"] as? String) ?? (item["host"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let detail: String
      switch tool.lowercased() {
      case "desktop_shell":
        detail = String(((args?["command"] as? String) ?? "").prefix(120))
      case "desktop_file", "desktop_send_file":
        detail = String(((args?["path"] as? String) ?? "").prefix(120))
      case "desktop_open":
        detail = String(((args?["target"] as? String) ?? "").prefix(120))
      default:
        detail = ""
      }
      let head = target.isEmpty ? tool : "\(tool) @ \(target)"
      lines.append(detail.isEmpty ? "• \(head)" : "• \(head): \(detail)")
    }
    return (allReadOnly, lines.joined(separator: "\n"))
  }

  private func notifyDesktopActionRejected(requestId: String) {
    let reqData = (try? JSONSerialization.data(withJSONObject: [requestId])) ?? Data("[\"\"]".utf8)
    let reqArrStr = String(data: reqData, encoding: .utf8) ?? "[\"\"]"
    let payload: [String: Any] = [
      "ok": false,
      "hostName": AccountSessionLanguage.text("本机", "Local"),
      "summaryText": AccountSessionLanguage.text("用户已拒绝在远程电脑执行该操作", "User declined remote desktop action"),
    ]
    let payloadData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    let payloadStr = String(data: payloadData, encoding: .utf8) ?? "{}"
    let js = "window.__diehaoOnDesktopResult && window.__diehaoOnDesktopResult((\(reqArrStr))[0], \(payloadStr));"
    mainWebView?.evaluateJavaScript(js, completionHandler: nil)
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard ownsView(message.webView), !securityPaused else { return }
    if message.name == "museLabel" {
      let origin = message.frameInfo.securityOrigin
      guard currentSpec.providerId == "muse", currentSpec.autoAlias, confirmedEmail == nil,
            message.frameInfo.isMainFrame, origin.protocol == "https",
            ["muse.ai", "www.muse.ai", "auth.meta.com", "accountscenter.meta.com", "www.meta.com", "meta.com"].contains(origin.host),
            let email = ProfileSafety.normalizedEmail(message.body as? String) else { return }
      loginHint = (email, ProcessInfo.processInfo.systemUptime)
      return
    }
    if message.name == "maamDownload" {
      handleJsDownloadMessage(message.body, webView: message.webView)
      return
    }
    guard message.name == "diehaoDesktop" else { return }
    guard let bodyStr = message.body as? String,
          let data = bodyStr.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let requestId = dict["requestId"] as? String,
          let rawJson = dict["rawJson"] as? String else {
      return
    }
    let originSpec = currentSpec
    guard let parsed = parseDesktopActionBatch(rawJson) else {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.ownsView(message.webView, spec: originSpec) else { return }
        self.notifyDesktopActionRejected(requestId: requestId)
      }
      return
    }
    let spec = currentSpec
    if parsed.allReadOnly {
      AccountSessionCoordinator.shared.emitDesktopActionRequested(
        spec: spec,
        requestId: requestId,
        rawJson: rawJson,
        approvedByUser: false
      )
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let self = self, self.viewIfLoaded?.window != nil, self.ownsView(message.webView, spec: spec), !self.securityPaused else { return }
      let alert = UIAlertController(
        title: AccountSessionLanguage.text("确认远程执行电脑操作", "Confirm Remote Desktop Action"),
        message: parsed.summary,
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(
        title: AccountSessionLanguage.text("拒绝", "Deny"),
        style: .cancel
      ) { [weak self] _ in
        guard let self, self.ownsView(message.webView, spec: spec) else { return }
        self.notifyDesktopActionRejected(requestId: requestId)
      })
      alert.addAction(UIAlertAction(
        title: AccountSessionLanguage.text("允许执行", "Allow"),
        style: .destructive
      ) { _ in
        AccountSessionCoordinator.shared.emitDesktopActionRequested(
          spec: spec,
          requestId: requestId,
          rawJson: rawJson,
          approvedByUser: true
        )
      })
      if self.presentedViewController == nil && !self.isBeingDismissed && !self.isBeingPresented {
        self.present(alert, animated: true)
      } else {
        AccountSessionCoordinator.shared.emitDesktopActionRequested(
          spec: spec,
          requestId: requestId,
          rawJson: rawJson,
          approvedByUser: false
        )
      }
    }
  }

  private var checkingEdgeBack = false

  @objc private func handleEdgeBack(_ gesture: UIScreenEdgePanGestureRecognizer) {
    guard gesture.state == .ended, !checkingEdgeBack, !isBeingDismissed,
          presentedViewController == nil, view.window != nil else { return }
    let delta = gesture.translation(in: view)
    let travel = gesture.edges == .left ? delta.x : -delta.x
    guard travel >= max(60, min(100, view.bounds.width * 0.16)), travel > abs(delta.y) * 1.7 else { return }
    let web = popupContainer.isHidden ? mainWebView : popupWebView
    guard let web, ownsView(web), web.scrollView.zoomScale <= web.scrollView.minimumZoomScale + 0.01 else { return }
    let point = gesture.location(in: view)
    let origin = view.convert(CGPoint(x: point.x - delta.x, y: point.y - delta.y), to: web)
    guard web.bounds.contains(origin) else { return }
    let spec = currentSpec
    let script = """
    (() => {
      if (window.getSelection()?.toString() || (window.visualViewport?.scale ?? 1) > 1.01) return false;
      let el=document.elementFromPoint(\(origin.x),\(origin.y));
      if (!el || el.closest('input,textarea,select,button,a,video,audio,canvas,[contenteditable=true],[role=slider],iframe')) return false;
      for (;el && el!==document.body;el=el.parentElement) {
        if (el.scrollWidth>el.clientWidth+4 && /auto|scroll/.test(getComputedStyle(el).overflowX)) return false;
      }
      return true;
    })()
    """
    checkingEdgeBack = true
    web.evaluateJavaScript(script, in: nil, in: Self.hintWorld) { [weak self, weak web] result in
      guard let self else { return }
      self.checkingEdgeBack = false
      guard case .success(let allowed) = result, allowed as? Bool == true, let web,
            self.ownsView(web, spec: spec), web === (self.popupContainer.isHidden ? self.mainWebView : self.popupWebView),
            !self.isBeingDismissed, self.presentedViewController == nil, self.view.window != nil else { return }
      guard !UIAccessibility.isReduceMotionEnabled else { self.handleBackTapped(); return }
      let surface = self.popupContainer.isHidden ? self.view! : self.popupContainer
      let offset = self.view.bounds.width * (delta.x < 0 ? -1 : 1)
      self.checkingEdgeBack = true
      UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut], animations: {
        surface.transform = CGAffineTransform(translationX: offset, y: 0)
      }) { [weak self, weak web] _ in
        defer { surface.transform = .identity }
        guard let self else { return }
        self.checkingEdgeBack = false
        guard let web, self.ownsView(web, spec: spec), web === (self.popupContainer.isHidden ? self.mainWebView : self.popupWebView),
              self.presentedViewController == nil, !self.isBeingDismissed else { return }
        self.finishBack(animated: false)
      }
    }
  }

  @objc private func handleBackTapped() { finishBack(animated: true) }

  private func finishBack(animated: Bool) {
    if popupWebView != nil {
      let visible = !popupContainer.isHidden
      closePopupWebView()
      if visible { return }
    }
    persistLegacyCookiesIfNeeded()
    probeTimer?.invalidate()
    probeTimer = nil
    cancelAllDownloads()
    let spec = currentSpec
    if #available(iOS 17.0, *), spec.providerId == "muse", !securityPaused,
       mainConnectorHost == nil, hasConfirmedAuth, consecutiveLoggedOutCount == 0, committedSent,
       let web = mainWebView, !web.isLoading, ownsView(web), let url = web.url,
       ["muse.ai", "www.muse.ai"].contains(url.host?.lowercased() ?? ""),
       url.scheme == "https", url.query == nil, url.fragment == nil,
       !["login", "logout", "auth", "callback", "challenge"].contains(where: { url.path.lowercased().contains($0) }),
       let entry = URL(string: spec.entryUrl), entry.query == nil, entry.fragment == nil,
       (entry.path == "/" || entry.path.isEmpty || entry.path == url.path),
       UIApplication.shared.applicationState == .active {
      mainWebView = nil
      MuseWarmPage.shared.park(web, spec: spec)
    }
    AccountSessionCoordinator.shared.emitActivityClosed(spec: spec)
    dismiss(animated: animated)
  }

  @objc private func handleReloadTapped() {
    // A reload is a deliberate user action, never an automatic challenge retry.
    securityPaused = false
    if !AccountSessionCoordinator.shared.mayReadProfile(currentSpec.uuid) {
      titleLabel.text = AccountSessionLanguage.text("正在复核登录状态", "Checking sign-in")
    }
    if let popup = popupWebView, !popupContainer.isHidden {
      popup.reload()
    } else {
      mainWebView?.reload()
    }
  }

  @objc private func handleClosePopupTapped() {
    closePopupWebView()
  }

  private func isMuseConnectorOAuthUrl(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
      return false
    }
    if host == "accounts.google.com" || host.hasSuffix(".accounts.google.com") {
      return false
    }
    var hasGithubFlowParam = false
    if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
       let items = comps.queryItems {
      let keys = Set(items.map(\.name))
      hasGithubFlowParam = !keys.isDisjoint(with: ["state", "setup_action", "installation_id", "return_to"])
    }
    let path = url.path.lowercased()
    let oauthPaths = [
      "/oauth", "/authorize", "/consent", "/connect/", "/connectors/", "/mcp/oauth",
      "/sso", "/login/oauth", "/dialog/oauth", "/installations", "/login/device",
      "/sessions/two-factor", "/sessions/verified-device",
    ]
    if host == "github.com" && oauthPaths.contains(where: { path.contains($0) }) { return true }
    if host == "github.com" || host.hasSuffix(".github.com") {
      if path == "/login"
        || path.hasPrefix("/login/")
        || path == "/session"
        || path.hasPrefix("/sessions/")
        || path.hasPrefix("/settings/installations")
        || path.hasPrefix("/settings/connections")
        || (path.hasPrefix("/apps/") && path.contains("/installations"))
        || (hasGithubFlowParam && (path.hasPrefix("/apps/") || path.hasPrefix("/login"))) {
        return true
      }
    }
    let brokerHosts = [
      "pipedream.com", "composio.dev", "nango.dev", "merge.dev", "paragon.com", "smithery.ai",
      "login.microsoftonline.com", "login.live.com", "auth.atlassian.com", "id.atlassian.com", "api.notion.com",
      "accounts.spotify.com", "okta.com", "auth0.com", "duosecurity.com",
      "open.feishu.cn", "open.larksuite.com", "login.dingtalk.com",
    ]
    return brokerHosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") })
  }

  private func museRoute(_ url: URL, in web: WKWebView, trustedStart: Bool) -> MuseNavigation.Route {
    let coordinator = AccountSessionCoordinator.shared
    let connector = web === popupWebView ? popupConnectorHost : mainConnectorHost
    return MuseNavigation.route(url,
      allowed: coordinator.hostMatchesAllowed(url, allowedHosts: currentSpec.allowedHosts),
      googleAuth: coordinator.isGoogleAuthSupportHost(url), connectorHost: connector,
      startConnector: (trustedStart || connector != nil) && isMuseConnectorOAuthUrl(url))
  }

  // Only a real top-level click can hand off without confirmation. A script
  // popup or server redirect needs an explicit choice; never replay a POST.
  private func finishMuseLink(_ web: WKWebView, destination: URL?, clicked: Bool = false) {
    let spec = currentSpec
    if web === popupWebView { closePopupWebView() }
    guard let main = mainWebView, ownsView(main, spec: spec),
          viewIfLoaded?.window != nil, presentedViewController == nil else { return }
    guard let url = destination, let host = url.host, !securityPaused else {
      showDownloadMessage(title: AccountSessionLanguage.text("无法打开链接", "Cannot open link"),
        message: AccountSessionLanguage.text("此跳转不符合当前账号的浏览规则。", "This navigation is not allowed for this profile."))
      return
    }
    let open = { [weak self, weak main] in
      guard let self, let main, self.ownsView(main, spec: spec), !self.securityPaused else { return }
      UIApplication.shared.open(url, options: [:]) { [weak self, weak main] ok in
        guard !ok, let self, let main, self.ownsView(main, spec: spec) else { return }
        self.showDownloadMessage(title: AccountSessionLanguage.text("浏览器打开失败", "Browser could not open link"), message: host)
      }
    }
    if clicked { open(); return }
    let alert = UIAlertController(title: AccountSessionLanguage.text("在系统浏览器打开？", "Open in browser?"),
      message: host, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: AccountSessionLanguage.text("取消", "Cancel"), style: .cancel))
    alert.addAction(UIAlertAction(title: AccountSessionLanguage.text("打开", "Open"), style: .default) { _ in open() })
    present(alert, animated: true)
  }

  private func closePopupWebView() {
    popupTrusted = false
    popupPublicGET = false
    popupConnectorHost = nil
    if let popup = popupWebView,
       popup.configuration.userContentController !== mainWebView?.configuration.userContentController {
      popup.configuration.userContentController.removeScriptMessageHandler(forName: "maamDownload")
      popup.configuration.userContentController.removeScriptMessageHandler(forName: "museLabel", contentWorld: Self.hintWorld)
    }
    popupWebView?.stopLoading()
    popupWebView?.removeFromSuperview()
    popupWebView = nil
    popupCommitted = false
    popupContainer.isHidden = true
    if #available(iOS 17.0, *) { syncMuseViewport(force: true) }
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard ownsView(webView) else { decisionHandler(.cancel); return }
    guard let url = navigationAction.request.url else {
      decisionHandler(.allow)
      return
    }
    let scheme = url.scheme?.lowercased() ?? ""
    let targetIsAllowed = AccountSessionCoordinator.shared.hostMatchesAllowed(url, allowedHosts: currentSpec.allowedHosts)
    let resolveSourceIsAllowed: () -> Bool = { [weak self, weak webView] in
      guard let self else { return false }
      let sourceUrl = navigationAction.sourceFrame.request.url
      let isPopupInitialFromAllowed = webView === self.popupWebView
        && !self.popupCommitted && (self.currentSpec.providerId != "muse" || self.popupTrusted)
        && (sourceUrl == nil || sourceUrl?.absoluteString == "about:blank")
        && AccountSessionCoordinator.shared.hostMatchesAllowed(self.mainWebView?.url, allowedHosts: self.currentSpec.allowedHosts)
      return isPopupInitialFromAllowed || AccountSessionCoordinator.shared.hostMatchesAllowed(
        sourceUrl, allowedHosts: self.currentSpec.allowedHosts
      )
    }
    let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
    if #available(iOS 14.5, *),
       (navigationAction.shouldPerformDownload || (isMainFrame && shouldTreatUrlAsDirectDownload(url, isPopup: webView === popupWebView || (currentSpec.providerId == "muse" && navigationAction.targetFrame == nil)))),
       (scheme == "https" || scheme == "blob" || scheme == "data"),
       targetIsAllowed || resolveSourceIsAllowed() {
      decisionHandler(.download)
      return
    }
    let abs = url.absoluteString
    if abs == "about:blank" || abs.hasPrefix("about:srcdoc") || abs.hasPrefix("blob:null/") || abs.hasPrefix("blob:https://") {
      decisionHandler(.allow)
      return
    }
    if !isMainFrame {
      let policy: WKNavigationActionPolicy =
        (scheme == "https" || scheme == "http" || scheme == "about" || scheme == "blob" || scheme == "data") ? .allow : .cancel
      decisionHandler(policy)
      return
    }
    if currentSpec.providerId == "muse" {
      let popup = webView === popupWebView
      let source = navigationAction.sourceFrame
      let initial = popup && !popupCommitted && popupTrusted
      let trusted = (source.isMainFrame || initial) && resolveSourceIsAllowed()
      let route = museRoute(url, in: webView, trustedStart: trusted)
      switch route {
      case .account, .connector:
        if navigationAction.targetFrame != nil {
          let host = route == .connector ? url.host?.lowercased() : nil
          let publicGET = navigationAction.request.httpMethod == "GET" && trusted &&
            route == .account && MuseNavigation.canShare(url) && !isMuseConnectorOAuthUrl(url)
          if popup {
            popupConnectorHost = host
            popupPublicGET = publicGET
          } else {
            mainConnectorHost = host
            mainPublicGET = publicGET
          }
        }
        decisionHandler(.allow)
      case .browser, .reject:
        let get = navigationAction.request.httpMethod == "GET"
        let click = navigationAction.navigationType == .linkActivated
        let offer = route == .browser && get && trusted && (click || navigationAction.navigationType == .other)
        decisionHandler(.cancel)
        if trusted || popup { finishMuseLink(webView, destination: offer ? url : nil, clicked: click && source.isMainFrame) }
      }
      return
    }
    if scheme != "https" {
      if webView === popupWebView && !popupCommitted { closePopupWebView() }
      decisionHandler(.cancel)
      return
    }
    if AccountSessionCoordinator.shared.isGoogleOAuthHost(url) && !currentSpec.allowedHosts.contains("*") {
      if currentSpec.providerId != "muse" {
        if webView === popupWebView {
          closePopupWebView()
        }
        AccountSessionCoordinator.shared.emitExternalAuthUnavailable(
          spec: currentSpec,
          reason: AccountSessionLanguage.text(
            "iOS 内置窗口暂不支持 Google OAuth，请使用 Chrome 登录后导入 Cookie",
            "Google OAuth is unavailable in embedded iOS WebView. Sign in via Chrome and import cookies."
          ),
          url: url.absoluteString
        )
        decisionHandler(.cancel)
        return
      }
    }
    if targetIsAllowed {
      if webView === popupWebView, let host = url.host {
        popupDomainLabel.text = "🔒 \(host)"
      }
      decisionHandler(.allow)
      return
    }
    if navigationAction.request.httpMethod == "GET",
       (navigationAction.navigationType == .linkActivated || navigationAction.navigationType == .other),
       resolveSourceIsAllowed() {
      decisionHandler(.allow)
      return
    }
    if webView === popupWebView && !popupCommitted { closePopupWebView() }
    decisionHandler(.cancel)
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
  ) {
    guard ownsView(webView) else { decisionHandler(.cancel); return }
    let response = navigationResponse.response
    let http = response as? HTTPURLResponse
    if navigationResponse.isForMainFrame, let status = http?.statusCode,
       ProfileSafety.shouldPause(status: status),
       AccountSessionCoordinator.shared.hostMatchesAllowed(response.url, allowedHosts: currentSpec.allowedHosts) {
      pauseForSafety(AccountSessionLanguage.text("服务返回安全限制或频率限制（HTTP \(status)）。请手动确认后再继续。",
        "The service returned a security or rate restriction (HTTP \(status)). Check manually before continuing."))
    }
    let disposition = http?.value(forHTTPHeaderField: "Content-Disposition")?
      .split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespacesAndNewlines)
    let isAttachment = disposition?.caseInsensitiveCompare("attachment") == .orderedSame
    let targetIsAllowed = AccountSessionCoordinator.shared.hostMatchesAllowed(
      response.url, allowedHosts: currentSpec.allowedHosts
    )
    let pageIsAllowed = AccountSessionCoordinator.shared.hostMatchesAllowed(
      webView.url, allowedHosts: currentSpec.allowedHosts
    )
    let isGoogleAuthSupport =
      currentSpec.providerId == "muse" && AccountSessionCoordinator.shared.isGoogleAuthSupportHost(response.url)
    let mime = response.mimeType?.lowercased() ?? ""
    let isHtmlMime = mime == "text/html" || mime == "application/xhtml+xml"
    let externalNonHtml = navigationResponse.isForMainFrame && !targetIsAllowed && !isGoogleAuthSupport && !mime.isEmpty && !isHtmlMime
    let directMediaResponse = navigationResponse.isForMainFrame && (
      shouldTreatUrlAsDirectDownload(response.url, isPopup: webView === popupWebView) ||
      (webView === popupWebView && !mime.isEmpty && !isHtmlMime && (mime.hasPrefix("image/") || mime.hasPrefix("video/") || mime.hasPrefix("audio/") || mime == "application/pdf"))
    )
    let isDownload = navigationResponse.isForMainFrame
      ? (isAttachment || !navigationResponse.canShowMIMEType || externalNonHtml || directMediaResponse)
      : (isAttachment && (targetIsAllowed || pageIsAllowed))
    let scheme = response.url?.scheme?.lowercased() ?? ""
    if #available(iOS 14.5, *), isDownload, (200..<300).contains(http?.statusCode ?? 200),
       (scheme == "https" || scheme == "blob" || scheme == "data") {
      decisionHandler(.download)
    } else if currentSpec.providerId == "muse", navigationResponse.isForMainFrame,
              let final = response.url, (scheme == "https" || scheme == "http") {
      let route = museRoute(final, in: webView, trustedStart: false)
      if route == .account || route == .connector {
        if webView === popupWebView { popupDomainLabel.text = final.host }
        decisionHandler(.allow)
      } else {
        // The final HTTP destination may differ from the action after a 30x.
        let wasGET = webView === popupWebView ? popupPublicGET : mainPublicGET
        decisionHandler(.cancel)
        finishMuseLink(webView, destination: route == .browser && wasGET && isHtmlMime ? final : nil)
      }
    } else if navigationResponse.isForMainFrame, scheme == "https", !targetIsAllowed, !isGoogleAuthSupport {
      if webView === popupWebView && !popupCommitted { closePopupWebView() }
      decisionHandler(.cancel)
    } else {
      decisionHandler(.allow)
    }
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    guard ownsView(webView) else { return }
    if webView === popupWebView {
      if currentSpec.providerId == "muse" {
        guard MuseNavigation.isContent(webView.url) else {
          if popupCommitted { closePopupWebView() }
          return
        }
        if let host = webView.url?.host { popupDomainLabel.text = host }
      }
      popupCommitted = true
      popupContainer.isHidden = false
      return
    }
    guard webView === mainWebView else { return }
    guard let url = webView.url, url.absoluteString != "about:blank" else { return }
    if !committedSent && AccountSessionCoordinator.shared.hostMatchesAllowed(url, allowedHosts: currentSpec.allowedHosts) {
      committedSent = true
      AccountSessionCoordinator.shared.emitPageCommitVisible(spec: currentSpec, url: url.absoluteString)
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard ownsView(webView) else { return }
    let spec = currentSpec
    if webView === mainWebView {
      if #available(iOS 17.0, *) { syncMuseViewport(force: true) }
      spinner.stopAnimating()
      persistLegacyCookiesIfNeeded()
      runProbeTick()
    }
    if currentSpec.providerId == "muse", AccountSessionCoordinator.shared.isGoogleOAuthHost(webView.url) {
      let checkJs = "(() => { const t = (document.body?.innerText || '').toLowerCase(); return t.includes('disallowed_useragent') || t.includes('403. that’s an error') || t.includes(\"403. that's an error\"); })()"
      webView.evaluateJavaScript(checkJs) { [weak self] result, _ in
        guard let self = self, (result as? Bool) == true else { return }
        DispatchQueue.main.async {
          guard self.ownsView(webView, spec: spec) else { return }
          if webView === self.popupWebView {
            self.closePopupWebView()
          }
          AccountSessionCoordinator.shared.emitExternalAuthUnavailable(
            spec: spec,
            reason: AccountSessionLanguage.text(
              "Google 安全策略禁止内置页授权，请改用邮箱/验证码登录，或在电脑端登录后同步登录态",
              "Google blocks embedded WebView sign-in. Use email/code login or sync your session from desktop."
            ),
            url: nil
          )
        }
      }
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    DispatchQueue.main.async { [weak self, weak webView] in
      guard let self = self, let webView = webView else { return }
      if webView === self.popupWebView {
        self.closePopupWebView()
        return
      }
      guard self.ownsView(webView), webView === self.mainWebView, !self.securityPaused else { return }
      let now = Date().timeIntervalSince1970
      guard now - self.lastProcessTerminateReloadAt >= 2.0 else { return }
      self.lastProcessTerminateReloadAt = now
      self.spinner.startAnimating()
      if webView.url != nil {
        webView.reload()
      } else if let entry = URL(string: self.currentSpec.entryUrl) {
        webView.load(URLRequest(url: entry))
      }
    }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    handleLoadError(webView, error: error)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    handleLoadError(webView, error: error)
  }

  private func handleLoadError(_ webView: WKWebView, error: Error) {
    guard ownsView(webView) else { return }
    let nsErr = error as NSError
    if webView === popupWebView {
      if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
        return
      }
      if nsErr.domain == "WebKitErrorDomain" && nsErr.code == 102 {
        return
      }
      if currentSpec.providerId == "muse" {
        closePopupWebView()
        showDownloadMessage(title: AccountSessionLanguage.text("网页加载失败", "Page failed to load"),
          message: AccountSessionLanguage.text("请检查网络或账号登录状态。", "Check your network or sign-in status."))
      } else if !popupCommitted { closePopupWebView() }
      return
    }
    guard webView === mainWebView else { return }
    spinner.stopAnimating()
    if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
      return
    }
    if nsErr.domain == "WebKitErrorDomain" && nsErr.code == 102 {
      return
    }
    if !committedSent {
      AccountSessionCoordinator.shared.emitSessionFailed(
        spec: currentSpec,
        reason: AccountSessionLanguage.text(
          "页面加载失败: \(nsErr.localizedDescription)",
          "Page load failed: \(nsErr.localizedDescription)"
        )
      )
    }
  }

  private func showDownloadMessage(title: String, message: String) {
    guard viewIfLoaded?.window != nil, !isBeingDismissed, presentedViewController == nil else { return }
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: AccountSessionLanguage.text("确定", "OK"), style: .default))
    present(alert, animated: true)
  }

  private func showDownloadFailure(_ error: Error) {
    showDownloadMessage(
      title: AccountSessionLanguage.text("下载失败", "Download failed"),
      message: error.localizedDescription
    )
  }

  private func shouldTreatUrlAsDirectDownload(_ url: URL?, isPopup: Bool) -> Bool {
    guard let url = url else { return false }
    let scheme = url.scheme?.lowercased() ?? ""
    if scheme == "data" { return true }
    guard scheme == "https" || scheme == "http" else { return false }
    let pathLower = url.path.lowercased()
    if pathLower.contains("/media/raw/") || pathLower.contains("/fs/raw/") {
      return true
    }
    if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
       let items = components.queryItems {
      for item in items {
        let name = item.name.lowercased()
        if name == "response-content-disposition" ||
           name == "content-disposition" ||
           name == "rscd" ||
           name == "download" ||
           name == "media_grant" ||
           name == "x-amz-signature" {
          return true
        }
      }
    }
    if isPopup {
      let ext = url.pathExtension.lowercased()
      if ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "svg", "mp4", "mov", "webm", "pdf", "zip"].contains(ext) {
        return true
      }
    }
    return false
  }

  private static func sanitizeDownloadFilename(_ rawName: String?, mimeType: String?) -> String {
    let leaf = (rawName ?? "").split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
    var cleaned = leaf.components(separatedBy: .controlCharacters)
      .joined()
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "*", with: "_")
      .replacingOccurrences(of: "?", with: "_")
      .replacingOccurrences(of: "\"", with: "_")
      .replacingOccurrences(of: "<", with: "_")
      .replacingOccurrences(of: ">", with: "_")
      .replacingOccurrences(of: "|", with: "_")
      .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    if cleaned.isEmpty {
      cleaned = "download_\(Int(Date().timeIntervalSince1970 * 1000))"
    }
    let ext = (cleaned as NSString).pathExtension
    if ext.isEmpty, let mime = mimeType?.split(separator: ";", maxSplits: 1).first {
      let cleanMime = String(mime).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let mapped: String?
      switch cleanMime {
      case "image/png": mapped = "png"
      case "image/jpeg", "image/jpg": mapped = "jpg"
      case "image/gif": mapped = "gif"
      case "image/webp": mapped = "webp"
      case "image/heic": mapped = "heic"
      case "image/heif": mapped = "heif"
      case "image/svg+xml": mapped = "svg"
      case "image/bmp": mapped = "bmp"
      case "video/mp4": mapped = "mp4"
      case "video/quicktime": mapped = "mov"
      case "video/webm": mapped = "webm"
      case "application/pdf": mapped = "pdf"
      case "application/zip": mapped = "zip"
      case "text/plain": mapped = "txt"
      case "application/json": mapped = "json"
      default: mapped = nil
      }
      if let mapped {
        cleaned += ".\(mapped)"
      }
    }
    return cleaned
  }

  private func persistDownloadedTempFile(_ tempFile: URL, suggestedName: String, mimeType: String?, spec: MobileAccountSessionSpec) {
    let fileManager = FileManager.default
    defer { try? fileManager.removeItem(at: tempFile.deletingLastPathComponent()) }
    guard AccountSessionCoordinator.shared.isCurrent(spec.switchSeq, spec.viewInstanceId), UUID(uuidString: spec.uuid) != nil else { return }
    do {
      let documents = try fileManager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      let directory = documents.appendingPathComponent("Downloads", isDirectory: true).appendingPathComponent(spec.uuid.lowercased(), isDirectory: true)
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
      let safeName = Self.sanitizeDownloadFilename(suggestedName, mimeType: mimeType)
      let baseUrl = URL(fileURLWithPath: safeName)
      let stem = baseUrl.deletingPathExtension().lastPathComponent
      let suffix = baseUrl.pathExtension.isEmpty ? "" : ".\(baseUrl.pathExtension)"
      var counter = 0
      while true {
        let name = counter == 0 ? safeName : "\(stem) (\(counter))\(suffix)"
        let destination = directory.appendingPathComponent(name, isDirectory: false)
        do {
          try fileManager.moveItem(at: tempFile, to: destination)
          DispatchQueue.main.async { [weak self] in
            guard let self, self.ownsView(self.mainWebView, spec: spec) else { return }
            self.finishSavedFileUi(destination: destination, filename: name, mimeType: mimeType ?? "", spec: spec)
          }
          return
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
          counter += 1
        }
      }
    } catch {
      DispatchQueue.main.async { [weak self] in
        self?.showDownloadFailure(error)
      }
    }
  }

  private func finishSavedFileUi(destination: URL, filename: String, mimeType: String, spec: MobileAccountSessionSpec) {
    if let mediaKind = IosMediaSaver.photoLibraryMediaKind(
      mimeType: mimeType,
      pathExtension: destination.pathExtension
    ) {
      IosMediaSaver.saveMediaFileToPhotoLibrary(fileUrl: destination, kind: mediaKind) { [weak self] savedToPhotos in
        guard let self = self, self.ownsView(self.mainWebView, spec: spec) else { return }
        if savedToPhotos {
          self.presentDownloadCompletedAlert(
            destination: destination,
            message: AccountSessionLanguage.text(
              "已保存到相册，并备份至「文件」→「YeeAgent」→ Downloads → \(spec.uuid)：\(filename)",
              "Saved to Photos and Files → YeeAgent → Downloads → \(spec.uuid): \(filename)"
            )
          )
        } else {
          IosMediaSaver.presentShareSheet(fileUrl: destination, from: self)
        }
      }
    } else {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.ownsView(self.mainWebView, spec: spec) else { return }
        self.presentDownloadCompletedAlert(
          destination: destination,
          message: AccountSessionLanguage.text(
            "已保存到「文件」→「YeeAgent」→ Downloads → \(spec.uuid)：\(filename)",
            "Saved in Files → YeeAgent → Downloads → \(spec.uuid): \(filename)"
          )
        )
      }
    }
  }

  private func presentDownloadCompletedAlert(destination: URL, message: String) {
    guard viewIfLoaded?.window != nil, !isBeingDismissed, presentedViewController == nil else { return }
    let alert = UIAlertController(
      title: AccountSessionLanguage.text("下载完成", "Download complete"),
      message: message,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(
      title: AccountSessionLanguage.text("分享 / 存储", "Share / Save"),
      style: .default
    ) { [weak self] _ in
      guard let self = self else { return }
      IosMediaSaver.presentShareSheet(fileUrl: destination, from: self)
    })
    alert.addAction(UIAlertAction(title: AccountSessionLanguage.text("确定", "OK"), style: .cancel))
    present(alert, animated: true)
  }

  private func handleJsDownloadMessage(_ body: Any, webView: WKWebView?) {
    guard let dict = body as? [String: Any],
          let action = dict["action"] as? String else { return }
    switch action {
    case "url":
      guard let rawUrl = dict["url"] as? String, !rawUrl.isEmpty else { return }
      let hintName = (dict["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if rawUrl.lowercased().hasPrefix("data:") {
        saveDataUrlDownload(rawUrl, hintName: hintName)
      } else if let targetUrl = URL(string: rawUrl),
                let scheme = targetUrl.scheme?.lowercased(),
                scheme == "https" || scheme == "http" {
        startNativeUrlDownload(targetUrl, hintName: hintName, webView: webView ?? mainWebView)
      }
    case "begin":
      guard let token = dict["token"] as? String, !token.isEmpty else { return }
      let hintName = (dict["filename"] as? String) ?? ""
      let mimeType = (dict["mimeType"] as? String) ?? ""
      let filename = Self.sanitizeDownloadFilename(hintName.isEmpty ? nil : hintName, mimeType: mimeType)
      let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("maam-jsdl-\(UUID().uuidString)", isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let tmpFile = tmpDir.appendingPathComponent(filename, isDirectory: false)
        FileManager.default.createFile(atPath: tmpFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tmpFile)
        jsDownloadLock.lock()
        jsDownloadSessions[token] = (fileUrl: tmpFile, handle: handle, filename: filename, mimeType: mimeType, totalBytes: 0)
        jsDownloadLock.unlock()
      } catch {
        try? FileManager.default.removeItem(at: tmpDir)
        showDownloadFailure(error)
      }
    case "chunk":
      guard let token = dict["token"] as? String,
            let b64 = dict["data"] as? String,
            let bytes = Data(base64Encoded: b64) else { return }
      jsDownloadLock.lock()
      guard var session = jsDownloadSessions[token] else {
        jsDownloadLock.unlock()
        return
      }
      if session.totalBytes + Int64(bytes.count) > Self.maxJsDownloadBytes {
        jsDownloadSessions.removeValue(forKey: token)
        jsDownloadLock.unlock()
        try? session.handle.close()
        try? FileManager.default.removeItem(at: session.fileUrl.deletingLastPathComponent())
        showDownloadMessage(
          title: AccountSessionLanguage.text("下载失败", "Download failed"),
          message: AccountSessionLanguage.text("文件超过 256MB 大小限制", "File exceeds 256MB limit")
        )
        return
      }
      do {
        try session.handle.write(contentsOf: bytes)
      } catch {
        jsDownloadSessions.removeValue(forKey: token)
        jsDownloadLock.unlock()
        try? session.handle.close()
        try? FileManager.default.removeItem(at: session.fileUrl.deletingLastPathComponent())
        showDownloadFailure(error)
        return
      }
      session.totalBytes += Int64(bytes.count)
      jsDownloadSessions[token] = session
      jsDownloadLock.unlock()
    case "finish":
      guard let token = dict["token"] as? String else { return }
      jsDownloadLock.lock()
      let session = jsDownloadSessions.removeValue(forKey: token)
      jsDownloadLock.unlock()
      guard let session else { return }
      try? session.handle.close()
      let spec = currentSpec
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        self?.persistDownloadedTempFile(session.fileUrl, suggestedName: session.filename, mimeType: session.mimeType, spec: spec)
      }
    case "fail":
      guard let token = dict["token"] as? String else { return }
      jsDownloadLock.lock()
      let session = jsDownloadSessions.removeValue(forKey: token)
      jsDownloadLock.unlock()
      if let session {
        try? session.handle.close()
        try? FileManager.default.removeItem(at: session.fileUrl.deletingLastPathComponent())
      }
      let reason = (dict["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      showDownloadMessage(
        title: AccountSessionLanguage.text("下载失败", "Download failed"),
        message: (reason?.isEmpty == false) ? reason! : AccountSessionLanguage.text("读取下载文件失败", "Failed to read download")
      )
    default:
      break
    }
  }

  private func saveDataUrlDownload(_ dataUrl: String, hintName: String) {
    guard let commaIdx = dataUrl.firstIndex(of: ",") else { return }
    let meta = String(dataUrl[dataUrl.index(dataUrl.startIndex, offsetBy: 5)..<commaIdx])
    let payload = String(dataUrl[dataUrl.index(after: commaIdx)...])
    let metaParts = meta.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    let isBase64 = metaParts.contains { $0.caseInsensitiveCompare("base64") == .orderedSame }
    let mimeType = metaParts.first.flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
    let filename = Self.sanitizeDownloadFilename(hintName.isEmpty ? nil : hintName, mimeType: mimeType)
    let spec = currentSpec
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let data: Data?
      if isBase64 {
        data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
      } else {
        data = payload.removingPercentEncoding?.data(using: .utf8) ?? payload.data(using: .utf8)
      }
      guard let data else {
        DispatchQueue.main.async {
          self?.showDownloadMessage(
            title: AccountSessionLanguage.text("下载失败", "Download failed"),
            message: AccountSessionLanguage.text("无效的数据下载链接", "Invalid data download link")
          )
        }
        return
      }
      let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("maam-datadl-\(UUID().uuidString)", isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let tmpFile = tmpDir.appendingPathComponent(filename, isDirectory: false)
        try data.write(to: tmpFile)
        self?.persistDownloadedTempFile(tmpFile, suggestedName: filename, mimeType: mimeType, spec: spec)
      } catch {
        try? FileManager.default.removeItem(at: tmpDir)
        DispatchQueue.main.async {
          self?.showDownloadFailure(error)
        }
      }
    }
  }

  private func startNativeUrlDownload(_ url: URL, hintName: String, webView: WKWebView?) {
    guard let wv = webView, ownsView(wv), !securityPaused else { return }
    let spec = currentSpec
    if #available(iOS 14.5, *) {
      var req = URLRequest(url: url)
      req.setValue(Self.safariUserAgent, forHTTPHeaderField: "User-Agent")
      wv.startDownload(using: req) { [weak self, weak wv] download in
        guard let self = self, let wv, self.ownsView(wv, spec: spec), !self.securityPaused else { download.cancel(nil); return }
        download.delegate = self
        let cleanHint = hintName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeDownloads[ObjectIdentifier(download)] = (
          download: download,
          file: nil,
          hintName: cleanHint.isEmpty ? nil : cleanHint,
          mimeType: nil
        )
      }
      return
    }

  }

  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    guard ownsView(webView), let mainStore = mainWebView?.configuration.websiteDataStore else { return nil }
    if #available(iOS 17.0, *) {
      guard configuration.websiteDataStore.identifier == mainStore.identifier else { return nil }
    }
    if let target = navigationAction.request.url,
       AccountSessionCoordinator.shared.isGoogleOAuthHost(target),
       !currentSpec.allowedHosts.contains("*"),
       currentSpec.providerId != "muse" {
      AccountSessionCoordinator.shared.emitExternalAuthUnavailable(
        spec: currentSpec,
        reason: AccountSessionLanguage.text(
          "iOS 内置窗口暂不支持 Google OAuth，请使用 Chrome 登录后导入 Cookie",
          "Google OAuth is unavailable in embedded iOS WebView. Sign in via Chrome and import cookies."
        ),
        url: target.absoluteString
      )
      return nil
    }
    closePopupWebView()
    configuration.allowsInlineMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = []
    if #available(iOS 14.0, *), UIDevice.current.userInterfaceIdiom == .pad {
      configuration.defaultWebpagePreferences.preferredContentMode = .desktop
    }
    let sharesMainContentController =
      mainWebView?.configuration.userContentController === configuration.userContentController
    if !sharesMainContentController {
      installLoginLabel(configuration.userContentController)
      configuration.userContentController.removeScriptMessageHandler(forName: "maamDownload")
      configuration.userContentController.add(WeakScriptMessageProxy(self), name: "maamDownload")
      configuration.userContentController.addUserScript(
        WKUserScript(source: Self.hookInitScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
      )
      configuration.userContentController.addUserScript(
        WKUserScript(source: Self.downloadBridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
      )
      if let tzScript = currentSpec.timezoneInitScript, !tzScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        configuration.userContentController.addUserScript(
          WKUserScript(source: tzScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
      }
    }
    let popup = WKWebView(frame: .zero, configuration: configuration)
    popup.navigationDelegate = self
    popup.uiDelegate = self
    popup.customUserAgent = Self.safariUserAgent
    popup.translatesAutoresizingMaskIntoConstraints = false
    popupWebSlot.addSubview(popup)
    NSLayoutConstraint.activate([
      popup.topAnchor.constraint(equalTo: popupWebSlot.topAnchor),
      popup.leadingAnchor.constraint(equalTo: popupWebSlot.leadingAnchor),
      popup.trailingAnchor.constraint(equalTo: popupWebSlot.trailingAnchor),
      popup.bottomAnchor.constraint(equalTo: popupWebSlot.bottomAnchor),
    ])
    popupWebView = popup
    popupCommitted = false
    if currentSpec.providerId == "muse" {
      popupTrusted = navigationAction.sourceFrame.isMainFrame && AccountSessionCoordinator.shared.hostMatchesAllowed(
        navigationAction.sourceFrame.request.url ?? webView.url, allowedHosts: currentSpec.allowedHosts)
      if popupTrusted, let target = navigationAction.request.url {
        let route = museRoute(target, in: popup, trustedStart: true)
        if route == .connector { popupConnectorHost = target.host?.lowercased() }
        popupPublicGET = route == .account && navigationAction.request.httpMethod == "GET"
          && MuseNavigation.canShare(target) && !isMuseConnectorOAuthUrl(target)
      }
      // A blank document may be followed by a scripted navigation. Never show
      // it, and don't leave an invisible popup suppressing keyboard updates.
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak popup] in
        guard let self, let popup, self.popupWebView === popup, self.ownsView(popup), !self.popupCommitted else { return }
        self.closePopupWebView()
        self.showDownloadMessage(title: AccountSessionLanguage.text("新窗口加载超时", "Window timed out"),
          message: AccountSessionLanguage.text("请返回原页面重新打开。", "Try the link again on the original page."))
      }
    }
    popupDomainLabel.text = navigationAction.request.url?.host.map { "🔒 \($0)" }
      ?? AccountSessionLanguage.text("登录窗口", "Sign-in window")
    return popup
  }

  func webViewDidClose(_ webView: WKWebView) {
    if webView === popupWebView {
      closePopupWebView()
    }
  }

  @available(iOS 15.0, *)
  func webView(
    _ webView: WKWebView,
    requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo,
    type: WKMediaCaptureType,
    decisionHandler: @escaping (WKPermissionDecision) -> Void
  ) {
    let url = URL(string: "https://\(origin.host)")
    if AccountSessionCoordinator.shared.hostMatchesAllowed(url, allowedHosts: currentSpec.allowedHosts) {
      decisionHandler(.prompt)
    } else {
      decisionHandler(.deny)
    }
  }

  private func runProbeTick() {
    let spec = currentSpec
    guard !securityPaused, ownsView(mainWebView, spec: spec) else { return }
    if let popup = popupWebView, !popupContainer.isHidden { return }

    guard let boundView = mainWebView else { return }
    let probedURL = boundView.url
    boundView.evaluateJavaScript(Self.identityProbeJs) { [weak self, weak boundView] result, _ in
      guard let self = self, let boundView, self.ownsView(boundView, spec: spec), !self.securityPaused,
            boundView.url == probedURL, self.popupWebView == nil || self.popupContainer.isHidden,
            let jsonStr = result as? String,
            let data = jsonStr.data(using: .utf8),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return
      }
      if dict["securityPaused"] as? Bool == true {
        self.pauseForSafety(AccountSessionLanguage.text("检测到网页安全验证或服务频率限制，已暂停自动检查。此状态不代表账号退出登录，请在网页中核实。", "Security verification or rate restriction detected. Automatic checks are paused; check the website manually."))
        return
      }
      let isAuth = (dict["auth"] as? Bool) ?? false
      let loggedOut = (dict["loggedOut"] as? Bool) ?? false

      if isAuth {
        if spec.providerId == "muse" {
          guard let url = probedURL, url.scheme == "https", url.port == nil || url.port == 443,
                ["muse.ai", "www.muse.ai"].contains(url.host?.lowercased() ?? "") else { return }
        }
        self.hasConfirmedAuth = true
        self.consecutiveLoggedOutCount = 0
        self.staleResetDone = false
        self.persistLegacyCookiesIfNeeded()
        let email = (dict["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let detected = ProfileSafety.normalizedEmail(dict["verifiedEmail"] as? String) {
          if ProfileSafety.identityMismatch(expected: self.confirmedEmail, detected: detected) {
            self.pauseForSafety(AccountSessionLanguage.text("检测到与此 Profile 已记录的账号不一致。请核对并手动登录正确的账号。",
              "The signed-in identity differs from this profile. Verify and sign in to the intended account."))
            return
          }
          self.confirmedEmail = detected
        }
        if !AccountSessionCoordinator.shared.mayReadProfile(spec.uuid) {
          if self.confirmedEmail != nil && ProfileSafety.normalizedEmail(dict["verifiedEmail"] as? String) == nil { return }
          AccountSessionCoordinator.shared.resumeProfile(spec.uuid)
          AccountSessionCoordinator.shared.emitProfileCheck(spec, paused: false)
        }
        let verified = ProfileSafety.normalizedEmail(dict["verifiedEmail"] as? String)
        let resolvedId = verified ?? (spec.providerId == "muse" || email.contains("@") ? "" : email)
        if spec.providerId == "muse", spec.autoAlias, self.confirmedEmail == nil {
          if let visible = ProfileSafety.normalizedEmail(dict["displayHint"] as? String) {
            self.profileHint = visible
          } else if let hint = self.loginHint, ProcessInfo.processInfo.systemUptime - hint.time < 300 {
            self.profileHint = hint.email
          }
          self.loginHint = nil
        } else {
          self.profileHint = nil
          self.loginHint = nil
        }
        if spec.autoAlias {
          let label = spec.providerId == "muse" ? (self.confirmedEmail ?? self.profileHint.map { "≈ " + $0 } ?? "") : resolvedId
          self.detectedDisplayAlias = label.isEmpty ? (spec.alias == "待登录账号" ? AccountSessionLanguage.text("已登录账号", "Signed-in account") : spec.alias) : label
          self.titleLabel.text = AccountSessionLanguage.localizeTitle("\(spec.providerName) · \(self.detectedDisplayAlias ?? spec.alias)")
        }
        let avatar = dict["avatar"] as? String
        let quotaText = dict["quotaText"] as? String
        let quotaPct = (dict["quotaPct"] as? NSNumber)?.intValue
        var detailJson: String? = nil
        if let detailObj = dict["quotaDetail"], !(detailObj is NSNull),
           let detailData = try? JSONSerialization.data(withJSONObject: detailObj),
           let str = String(data: detailData, encoding: .utf8) {
          detailJson = str
        }
        AccountSessionCoordinator.shared.emitIdentityDetected(
          spec: spec,
          identity: resolvedId,
          displayHint: self.profileHint,
          avatarUrl: avatar,
          quotaText: quotaText,
          quotaPercent: quotaPct,
          quotaDetailJson: detailJson
        )
      } else if loggedOut {
        self.consecutiveLoggedOutCount += 1
        if self.consecutiveLoggedOutCount >= 2 {
          AccountSessionCoordinator.shared.emitSessionLoggedOut(spec: spec)
          if self.hasConfirmedAuth { self.loginHint = nil }
          self.hasConfirmedAuth = false
          self.profileHint = nil
          self.detectedDisplayAlias = nil
          if spec.autoAlias { self.titleLabel.text = spec.providerName }
        }
      }
    }
  }

  @available(iOS 17.0, *)
  private static func buildHttpConnectProxyConfig(raw: String) -> ProxyConfiguration? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed),
          url.scheme?.lowercased() == "http",
          let host = url.host,
          !host.isEmpty else {
      return nil
    }
    guard let portVal = UInt16(exactly: url.port ?? 80), portVal > 0,
          let nwPort = NWEndpoint.Port(rawValue: portVal) else {
      return nil
    }
    let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
    var cfg = ProxyConfiguration(httpCONNECTProxy: endpoint)
    cfg.allowFailover = false
    return cfg
  }

  // Only a deliberate login action, never arbitrary typing. This isolated
  // world can propose a label, but cannot confirm identity or authentication.
  private static let loginLabelScript = #"""
(() => {
  if (location.protocol !== 'https:' || !['muse.ai','www.muse.ai','auth.meta.com','accountscenter.meta.com','www.meta.com','meta.com'].includes(location.hostname)) return;
  const submit = event => {
    if (!event.isTrusted) return;
    const button = event.type === 'click' ? event.target.closest('button,[role="button"]') : null;
    if (event.type === 'click' && (!button || !/^(continue|next|log in|sign in|send code|继续|下一步|登录|发送验证码)$/i.test(button.innerText.trim()))) return;
    const form = button ? button.closest('form,[role="dialog"],main,[role="main"]') : event.target;
    if (!form || form.closest?.('article,[role="log"],[data-message-id],[data-testid*="share" i],[data-testid*="contact" i]') ||
        form.querySelector('textarea,[contenteditable="true"],[data-message-id]') ||
        /share with|invite members|contacts|邀请成员|分享给|联系人/i.test(form.innerText)) return;
    if (!/^(?:\/[^/]+)?\/(?:login|signin|auth|oauth|signup)(?:\/|$)/i.test(location.pathname) &&
        !/log in|sign in|登录|验证码|verification code|continue with email|使用邮箱继续/i.test(form.innerText)) return;
    const fields = Array.from(form.querySelectorAll('input[type="email"],input[autocomplete="username"],input[autocomplete="email"],input[name="email"],input[inputmode="email"],input[name="username"],input[autocomplete~="username"],input[autocomplete~="email"]'))
      .filter(el => !el.disabled && !el.readOnly && ['text','email'].includes(el.type) && el.getBoundingClientRect().width > 20);
    if (fields.length !== 1) return;
    const email = fields[0].value.trim().toLowerCase();
    if (/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) window.webkit.messageHandlers.museLabel.postMessage(email);
  };
  document.addEventListener('submit',submit,true);
  document.addEventListener('click',submit,true);
})();
"""#

  private static let hookInitScript = #"""
(() => {
  try {
    if (location.protocol !== 'https:') return;
    if (window !== window.top) return;
    if (window.__maamNetHooked) return;
    window.__maamNetHooked = true;
    const initHost = (location.hostname || '').toLowerCase();
    const isPrimaryHost = initHost === 'muse.ai' || initHost.endsWith('.muse.ai') || initHost === 'app.hark.com' || initHost.endsWith('.hark.com') || initHost === 'cue.im' || initHost.endsWith('.cue.im') || initHost === 'manus.im' || initHost.endsWith('.manus.im') || initHost === 'doubao.com' || initHost.endsWith('.doubao.com');
    const authCheck = window.__maamAuthCheck || { status: 'unknown', checkedAt: 0, inflight: false };
    window.__maamAuthCheck = authCheck;
    const markAuthInvalid = () => {
      authCheck.status = 'invalid';
      authCheck.checkedAt = Date.now();
      window.__yeeagentVerifiedEmail = "";
      window.__yeeViewerLabel = "";
      bootBudget = 0; // Never reuse the previous login's bootstrap after logout.
      earlyIdentity = null;
      authEpoch++;
      window.__maamQuota = null;
      window.__maamQuotaDetail = null;
      try {
        localStorage.removeItem('__maam_cached_quota__');
        localStorage.removeItem('__maam_cached_quota_detail_v2__');
      } catch (_) {}
    };
    // YeeAgent: only inspect explicit identity fields from an authenticated, same-origin account response.
    // Never promote an email found in a conversation or a login form to verified identity.
    const readMuseIdentity = (payload) => {
      if (!payload || typeof payload !== 'object' || Array.isArray(payload)) return '';
      const roots = [payload, payload.user, payload.account, payload.profile, payload.viewer,
        payload.data, payload.data?.user, payload.data?.account, payload.data?.profile, payload.data?.viewer, payload.me, payload.currentUser, payload.current_user,
        payload.data?.me, payload.data?.currentUser, payload.data?.current_user,
        payload.session?.user, payload.data?.session?.user, payload.viewer?.account, payload.data?.viewer?.account,
        payload.viewer?.profile, payload.data?.viewer?.profile, payload.user?.profile, payload.data?.user?.profile];
      const candidates = new Set();
      for (const node of roots) {
        if (!node || typeof node !== 'object' || Array.isArray(node)) continue;
        for (const key of ['email', 'userEmail', 'user_email', 'primaryEmail', 'primary_email',
          'emailAddress', 'email_address', 'login_email', 'loginEmail', 'account_email', 'accountEmail',
          'verified_email', 'verifiedEmail']) {
          const value = node[key];
          if (typeof value === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value.trim())) candidates.add(value.trim().toLowerCase());
        }
      }
      return candidates.size === 1 ? [...candidates][0] : '';
    };
    // Only inspect structured current-user records. No text search in RSC, messages or user content.
    const viewerLabel = payload => {
      const labels = new Set();
      for (const root of [payload, payload?.data, payload?.props?.pageProps, payload?.settings, payload?.session]) {
        if (!root || typeof root !== 'object') continue;
        for (const item of [root.viewer, root.currentUser, root.current_user, root.currentAccount, root.session?.user]) {
          if (!item || typeof item !== 'object') continue;
          const email = readMuseIdentity({user:item}) || readMuseIdentity({email:item.contact_email ?? item.contactEmail});
          if (email) labels.add(email);
        }
      }
      return labels.size === 1 ? [...labels][0] : '';
    };
    const readViewerRows = text => {
      const labels = new Set();
      if (typeof text !== 'string' || text.length > 400000) return '';
      for (const line of text.split('\n',300)) {
        if (!/^(?:[0-9a-f]+:)?\{/.test(line)) continue;
        try {
          const label = viewerLabel(JSON.parse(line.replace(/^[0-9a-f]+:/,'')));
          if (label) labels.add(label);
        } catch {}
      }
      return labels.size === 1 ? [...labels][0] : '';
    };
    // WebKit can finish navigation before the page receives its viewer rows.
    // Reuse the normal probe ticks, never poll profile endpoints.
    let bootBudget = 8;
    let earlyIdentity = null;
    const accountSurface = () => /^\/(?:settings|account|profile)?\/?$/.test(location.pathname);
    const privateContent = 'article,[role="log"],[contenteditable="true"],[data-message-id],[data-testid*="chat-message" i],[data-testid*="share" i],[data-testid*="contact" i],[data-testid*="member" i],[data-testid*="invite" i]';
    window.__yeeMuseLabel = () => {
      if (authCheck.status !== 'ok' || window.__yeeagentRestricted) return '';
      const labels = new Set();
      if (bootBudget > 0 && !window.__yeeViewerLabel && accountSurface()) {
        bootBudget--;
        const data = document.getElementById?.('__NEXT_DATA__');
        if (data?.type === 'application/json') labels.add(readViewerRows(data.textContent));
        const flight = window.__next_f;
        if (Array.isArray(flight)) {
          let text = '';
          for (const row of flight.slice(0,100)) {
            if (row?.[0] === 1 && typeof row[1] === 'string') text += row[1];
            if (text.length > 400000) break;
          }
          labels.add(readViewerRows(text));
        }
        labels.delete('');
        if (labels.size === 1) window.__yeeViewerLabel = [...labels][0];
        labels.clear();
      }
      // Only visible, read-only account controls, never text in the chat timeline.
      for (const el of document.querySelectorAll('[data-testid="account-email"],[data-testid="user-email"],[data-testid="profile-email"],[role="menu"] [data-testid="account-header"]')) {
        if (!el.getBoundingClientRect().width || el.closest(privateContent) || el.isContentEditable || (el.tagName === 'INPUT' && !el.readOnly)) continue;
        const value = readMuseIdentity({email:el.value || el.innerText});
        if (value) labels.add(value);
      }
      for (const panel of document.querySelectorAll('[role="dialog"],[role="menu"],[data-testid="account-menu"]')) {
        if (!panel.getBoundingClientRect().width || panel.closest(privateContent) ||
            panel.querySelector(privateContent + ',textarea') || panel.closest('[role="dialog"]') && !accountSurface()) continue;
        const lines = (panel.innerText || '').split('\n').map(x => x.trim()).filter(Boolean);
        if (!lines.some(x => /^(?:my account|account settings|personal details|manage account|我的账号|我的账户|账号设置|账户设置|个人资料|个人信息|管理账户|管理账号|sign out|log out|退出登录|登出)$/i.test(x))) continue;
        if (lines.some(x => /invite|share|contact|recipient|members|switch account|邀请|分享|共享|联系[人簿]|收件人|成员|切换账[号户]|切换账号/i.test(x))) continue;
        for (const line of lines) {
          const email = readMuseIdentity({email:line});
          if (email) labels.add(email);
        }
      }
      return labels.size === 1 ? [...labels][0] : labels.size ? '' : window.__yeeViewerLabel || '';
    };
    const acceptMuseIdentity = (payload) => {
      const value = readMuseIdentity(payload);
      if (value) window.__yeeagentVerifiedEmail = value;
      else if (isMuse) {
        const hint = viewerLabel(payload) || readMuseIdentity({email:payload.user?.contact_email ?? payload.contact_email});
        if (hint) window.__yeeViewerLabel = hint;
      }
    };
    // A forbidden optional endpoint is not a forbidden account.
    // Stop our own network probes on any restriction; never retry automatically.
    // Only authoritative authentication responses / actual rate limits warrant a global pause.
    const classifyRestriction = (path, status, ownProbe = false) => {
      if (status !== 403 && status !== 429) return 'none';
      if (status === 429) return 'pause';
      if (!ownProbe && (path === '/api/auth/check' || path === '/user.v1.UserService/UserInfo' ||
          path === '/passport/account/info/v2/')) return 'pause';
      return 'probe-only';
    };
    const noteRestriction = (path, status, ownProbe = false) => {
      const kind = classifyRestriction(path, status, ownProbe);
      if (kind === 'none') return false;
      window.__yeeagentProbeStopped = true;
      if (kind === 'pause') window.__yeeagentRestricted = true;
      return true;
    };
    const markAuthOk = () => {
      authCheck.status = 'ok';
      authCheck.checkedAt = Date.now();
    };
    const setQuota = (text, pct) => {
      if (!text) return;
      const cleanPct = typeof pct === 'number' && Number.isFinite(pct) ? Math.max(0, Math.min(100, Math.round(pct))) : null;
      const obj = { text: String(text).slice(0, 48), pct: cleanPct };
      window.__maamQuota = obj;
      try { localStorage.setItem('__maam_cached_quota__', JSON.stringify(obj)); } catch (_) {}
    };
    const saveDetail = (detail) => {
      if (!detail || !detail.planLabel) return;
      window.__maamQuotaDetail = detail;
      try { localStorage.setItem('__maam_cached_quota_detail_v2__', JSON.stringify(detail)); } catch (_) {}
      const rem = typeof detail.planUsedPercent === 'number' ? Math.max(0, Math.min(100, 100 - detail.planUsedPercent)) : null;
      setQuota(detail.planValue || detail.planLabel, rem);
    };
    const formatHarkReset = (iso) => {
      if (!iso || typeof iso !== 'string') return null;
      const d = new Date(iso);
      if (Number.isNaN(d.getTime())) return null;
      const pad = (n) => String(n).padStart(2, '0');
      const hhmm = pad(d.getHours()) + ':' + pad(d.getMinutes());
      const now = new Date();
      const diffDays = Math.round((new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime() - new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime()) / 86400000);
      if (diffDays === 0) return '今天 ' + hhmm + ' 重置';
      if (diffDays === 1) return '明天 ' + hhmm + ' 重置';
      return (d.getMonth() + 1) + '月' + d.getDate() + '日 ' + hhmm + ' 重置';
    };
    const mapHarkSub = (node) => {
      if (!(location.hostname || '').toLowerCase().endsWith('hark.com')) return null;
      if (!node || typeof node !== 'object') return null;
      const meters = (node.meters && typeof node.meters === 'object' ? (node.meters.harkTokens || node.meters) : null)
        || (node.harkTokens && typeof node.harkTokens === 'object' ? node.harkTokens : null)
        || (('dailyLimit' in node || 'poolLimit' in node) ? node : null);
      if (meters && typeof meters === 'object' && (typeof meters.dailyLimit === 'number' || typeof meters.poolLimit === 'number')) {
        const rawPlan = (node.plan && node.plan.name) || node.planName || (typeof node.plan === 'string' ? node.plan : '') || '';
        const shortPlan = String(rawPlan).replace(/^hark\s+/i, '').trim();
        const hasDaily = typeof meters.dailyLimit === 'number' && meters.dailyLimit > 0 && typeof meters.dailyUsed === 'number';
        const hasMonthly = typeof meters.poolLimit === 'number' && meters.poolLimit > 0 && typeof meters.poolUsed === 'number';
        if (hasDaily || hasMonthly) {
          const dailyPct = hasDaily ? Math.max(0, Math.min(100, Math.round((meters.dailyUsed / meters.dailyLimit) * 100))) : null;
          const monthlyPct = hasMonthly ? Math.max(0, Math.min(100, Math.round((meters.poolUsed / meters.poolLimit) * 100))) : null;
          if (hasDaily) {
            return {
              planLabel: shortPlan ? (shortPlan + ' · 每日') : '每日上限',
              planValue: '已使用 ' + dailyPct + '%',
              planSubtext: formatHarkReset(meters.dailyResetsAt),
              planUsedPercent: dailyPct,
              extraLabel: hasMonthly ? '每月上限' : null,
              extraValue: hasMonthly ? ('已使用 ' + monthlyPct + '%') : null,
              extraSubtext: hasMonthly ? formatHarkReset(meters.poolResetsAt) : null,
              extraUsedPercent: monthlyPct
            };
          }
          return {
            planLabel: shortPlan ? (shortPlan + ' · 每月') : '每月上限',
            planValue: '已使用 ' + monthlyPct + '%',
            planSubtext: formatHarkReset(meters.poolResetsAt),
            planUsedPercent: monthlyPct,
            extraLabel: null, extraValue: null, extraSubtext: null, extraUsedPercent: null
          };
        }
      }
      return null;
    };
    const mapSub = (node) => {
      if (!node || typeof node !== 'object') return null;
      const harkRes = mapHarkSub(node);
      if (harkRes) return harkRes;
      const s = (node.subscription && typeof node.subscription === 'object' && node.subscription.usage) ? node.subscription : node;
      const u = s.usage;
      if (!u || typeof u !== 'object') return null;
      if (!('state' in u) && !('percentUsed' in u) && !('percent_used' in u) && !('quotaStatus' in u) && !('quota_status' in u)) return null;
      const subType = s.subscriptionType || s.subscription_type || '';
      const tierName = (s.tier && typeof s.tier.name === 'string' && s.tier.name.trim()) || '';
      const planLabel = (typeof s.usageRowLabel === 'string' && s.usageRowLabel.trim()) || (typeof s.usage_row_label === 'string' && s.usage_row_label.trim()) || tierName || (subType === 'PAID' ? '订阅版' : subType === 'FREE' ? '免费版' : '基础额度');
      const rawPct = typeof u.percentUsed === 'number' ? u.percentUsed : u.percent_used;
      const qStatus = u.quotaStatus || u.quota_status || '';
      let planUsedPercent = null;
      if (u.state !== 'UNLIMITED' && typeof rawPct === 'number' && Number.isFinite(rawPct)) {
        planUsedPercent = Math.max(0, Math.min(100, Math.round(rawPct)));
      } else if (qStatus === 'DEPLETED') {
        planUsedPercent = 100;
      }
      const rawVal = (typeof s.usageRowValueLabel === 'string' && s.usageRowValueLabel.trim()) || (typeof s.usage_row_value_label === 'string' && s.usage_row_value_label.trim()) || '';
      const planValue = rawVal || (u.state === 'UNLIMITED' ? '无限额度' : planUsedPercent !== null ? ('已使用 ' + planUsedPercent + '%') : qStatus === 'DEPLETED' ? '已用尽' : '额度充足');
      let planSubtext = (typeof s.statusSubtitle === 'string' && s.statusSubtitle.trim()) || (typeof s.status_subtitle === 'string' && s.status_subtitle.trim()) || null;
      const topupVal = (typeof s.topupRowValueLabel === 'string' && s.topupRowValueLabel.trim()) || (typeof s.topup_row_value_label === 'string' && s.topup_row_value_label.trim()) || '';
      const topupBal = typeof s.topupBalance === 'number' ? s.topupBalance : s.topup_balance;
      const topupTot = typeof s.topupTotal === 'number' ? s.topupTotal : s.topup_total;
      let extraLabel = null, extraValue = null, extraSubtext = null, extraUsedPercent = null;
      if (topupVal || (typeof topupTot === 'number' && topupTot > 0)) {
        extraLabel = (typeof s.topupRowLabel === 'string' && s.topupRowLabel.trim()) || '额外的使用额度';
        if (typeof topupTot === 'number' && topupTot > 0 && typeof topupBal === 'number') {
          extraUsedPercent = Math.max(0, Math.min(100, Math.round(((topupTot - topupBal) / topupTot) * 100)));
        }
        extraValue = topupVal || (extraUsedPercent !== null ? ('已使用 ' + extraUsedPercent + '%') : null);
        extraSubtext = '从不过期';
      }
      return { planLabel, planValue, planSubtext, planUsedPercent, extraLabel, extraValue, extraSubtext, extraUsedPercent };
    };
    const inspectNode = (node, depth, skipSub) => {
      if (!node || typeof node !== 'object' || depth > 8) return;
      if (Array.isArray(node)) {
        for (let i = 0; i < node.length && i < 20; i++) inspectNode(node[i], depth + 1, skipSub);
        return;
      }
      let nextSkip = Boolean(skipSub);
      if (!nextSkip) {
        const mapped = mapSub(node);
        if (mapped) { saveDetail(mapped); nextSkip = true; }
      }
      const keys = Object.keys(node);
      for (let i = 0; i < keys.length && i < 32; i++) {
        const v = node[keys[i]];
        if (v && typeof v === 'object') inspectNode(v, depth + 1, nextSkip);
      }
    };
    const inspectText = (txt) => {
      if (typeof txt !== 'string' || txt.length < 2 || txt.length > 400000) return;
      if (!/percent_used|percentUsed|quota_status|quotaStatus|usage_row_value_label|usageRowValueLabel|email|credits|billing|subscription|harkTokens|dailyLimit|poolLimit|meters/i.test(txt)) return;
      try { inspectNode(JSON.parse(txt), 0, false); return; } catch (_) {}
      const lines = txt.split('\n');
      for (let i = 0; i < lines.length && i < 200; i++) {
        const idx = lines[i].indexOf(':');
        if (idx > 0 && idx < 12) {
          const rest = lines[i].slice(idx + 1).trim();
          if (rest.startsWith('{') || rest.startsWith('[')) {
            try { inspectNode(JSON.parse(rest), 0, false); } catch (_) {}
          }
        }
      }
    };
    const isMuse = initHost === 'muse.ai' || initHost.endsWith('.muse.ai');
    let authEpoch = 0;
    const identityOrigin = ['muse.ai','www.muse.ai'].includes(initHost) && !location.port;
    // A response observed before authentication may only provide a short-lived
    // label for this document's first successful check, never a verified ID.
    const rememberEarly = payload => {
      const email = readMuseIdentity(payload) || viewerLabel(payload);
      if (!email) return;
      if (!earlyIdentity) earlyIdentity = {email, time:Date.now(), epoch:authEpoch};
      if (email !== earlyIdentity.email) earlyIdentity.email = '';
    };
    const acceptAuth = (payload, generation) => {
      if (generation !== authEpoch || window.__yeeagentRestricted || !payload) return;
      // Keep a verified session on an ambiguous error envelope, just as the native probe does.
      const early = earlyIdentity;
      earlyIdentity = null;
      if (payload.error != null) return;
      if (payload.authenticated === false) { markAuthInvalid(); return; }
      if (payload.ok === true || payload.authenticated === true) {
        if (identityOrigin && payload.ok !== false) {
          acceptMuseIdentity(payload);
          if (early?.email && (early.epoch === generation || (early.epoch === 0 && generation === 1)) &&
              Date.now() - early.time < 15000 && !window.__yeeagentVerifiedEmail && !window.__yeeViewerLabel)
            window.__yeeViewerLabel = early.email;
        }
        markAuthOk();
      }
    };
    const origFetch = window.fetch;
    if (isPrimaryHost && typeof origFetch === 'function') {
      const UPLOAD_PATH_RE = /\/(?:fs\/|upload|files\/|attachments?\/|media\/|presign|blob)/i;
      const isBinaryReqBody = (body) => {
        if (!body) return false;
        try {
          if (typeof FormData !== 'undefined' && body instanceof FormData) return true;
          if (typeof Blob !== 'undefined' && body instanceof Blob) return true;
          if (body instanceof ArrayBuffer || ArrayBuffer.isView(body)) return true;
          if (typeof ReadableStream !== 'undefined' && body instanceof ReadableStream) return true;
        } catch (_) {}
        return false;
      };
      window.fetch = function(...args) {
        const reqUrl = args[0] instanceof URL ? args[0].href : typeof args[0] === 'string' ? args[0] : (args[0] && args[0].url) || '';
        const reqInit = args[1];
        const reqMethod = String((reqInit && reqInit.method) || (args[0] && args[0].method) || 'GET').toUpperCase();
        const isUploadReq = reqMethod === 'PUT' || isBinaryReqBody(reqInit && reqInit.body);
        let authRequest = false;
        try {
          const u = new URL(reqUrl,location.origin);
          authRequest = isMuse && u.origin === location.origin && u.pathname === '/api/auth/check';
        } catch (_) {}
        const generation = authRequest ? ++authEpoch : authEpoch;
        const p = origFetch.apply(this, args);
        p.then((res) => {
          try {
            const parsedUrl = new URL(reqUrl || '', location.origin);
            const path = (parsedUrl.origin === location.origin || parsedUrl.hostname === 'api.manus.im') ? parsedUrl.pathname : '';
            if (path && noteRestriction(path, res.status)) return;
            if (isMuse && generation !== authEpoch) return;
            if (window.__yeeagentRestricted === true) return;
            if (res.status === 401 && (!isMuse || !res.redirected) && (path.startsWith('/api/') || parsedUrl.hostname === 'api.manus.im')) {
              if ((initHost === 'muse.ai' || initHost.endsWith('.muse.ai')) && path !== '/api/auth/check') {
                if (typeof window.__maamVerifySession === 'function') window.__maamVerifySession(true);
              } else {
                markAuthInvalid();
              }
            } else if (isMuse) {
              if (res.ok && path === '/api/chat/send' && authCheck.status !== 'invalid') markAuthOk();
            } else if (res.ok && (path === '/api/client-version' || path === '/api/auth/check' || path === '/api/profile' || path === '/api/billing/summary' || path === '/user.v1.UserService/UserInfo' || path.startsWith('/agents.v1.AgentsService/') || path.startsWith('/api/chat'))) markAuthOk();
            const ct = (res.headers && res.headers.get('content-type')) || '';
            const contentLen = parseInt((res.headers && res.headers.get('content-length')) || '0', 10) || 0;
            const skipBodyClone = !path || isUploadReq || res.bodyUsed || contentLen > 1048576 || UPLOAD_PATH_RE.test(path);
            const museResponse = !skipBodyClone && isMuse && parsedUrl.origin === location.origin && res.ok && !res.redirected;
            if (museResponse && (authRequest || path === '/api/profile' || path === '/api/me' || path === '/api/users/me' || path === '/api/auth/session')) {
              res.clone().json().then((payload) => {
                if (authRequest) { acceptAuth(payload, generation); return; }
                if (generation !== authEpoch || authCheck.status === 'invalid' || window.__yeeagentRestricted) return;
                if (!identityOrigin || reqMethod !== 'GET' || parsedUrl.search || !payload || payload.error != null ||
                    payload.ok === false || payload.authenticated === false) return;
                if (authCheck.status !== 'ok') { rememberEarly(payload); return; }
                acceptMuseIdentity(payload);
              }).catch(() => {});
            }
            if (museResponse && identityOrigin && ct.includes('text/x-component') && /^\/(?:settings|account|profile)?\/?$/.test(path)) {
              res.clone().text().then(text => {
                if (generation !== authEpoch || authCheck.status === 'invalid' || window.__yeeagentRestricted) return;
                const hint = readViewerRows(text);
                if (hint && authCheck.status === 'ok') window.__yeeViewerLabel = hint;
                else if (hint) rememberEarly({email:hint});
              }).catch(() => {});
            }
            if (!skipBodyClone && !ct.includes('event-stream') && !ct.includes('ndjson') && !ct.includes('stream') && (ct.includes('json') || ct.includes('text'))) {
              res.clone().text().then(inspectText).catch(() => {});
            }
          } catch (_) {}
        }).catch(() => {});
        return p;
      };
    }
    window.__maamVerifySession = async (force) => {
      if (window.__yeeagentRestricted === true || window.__yeeagentProbeStopped === true || authCheck.inflight || typeof origFetch !== 'function') return;
      const now = Date.now();
      if (!force && authCheck.checkedAt && now - authCheck.checkedAt < 12000) return;
      authCheck.inflight = true;
      try {
        if ((initHost === 'muse.ai' || initHost.endsWith('.muse.ai'))) {
          const generation = authEpoch;
          const r1 = await origFetch.call(window, '/api/client-version', { credentials: 'same-origin', cache: 'no-store' });
            if (generation !== authEpoch || window.__yeeagentProbeStopped) return;
          if (r1 && noteRestriction('/api/client-version', r1.status, true)) return;
          if (r1 && r1.status === 401) { authCheck.checkedAt = Date.now(); return; }
          if (r1 && r1.ok) {
            const r2 = await origFetch.call(window, '/api/auth/check', { method: 'POST', credentials: 'include', cache: 'no-store', headers: {'Content-Type':'application/json'}, body: '{}' });
            if (generation !== authEpoch || window.__yeeagentProbeStopped) return;
            if (r2 && noteRestriction('/api/auth/check', r2.status, true)) return;
            if (r2 && !r2.redirected && r2.status === 401) { markAuthInvalid(); return; }
            if (r2 && r2.ok && !r2.redirected) {
              const auth = await r2.clone().json().catch(() => null);
              if (!window.__yeeagentProbeStopped) acceptAuth(auth, generation);
              return;
            }
          }
        } else if (initHost.endsWith('hark.com')) {
          const r = await origFetch.call(window, '/api/profile', { credentials: 'include', cache: 'no-store' });
          if (r && noteRestriction('/api/profile', r.status, true)) return;
          if (r && r.status === 401) { markAuthInvalid(); return; }
          if (r && r.ok) { const profile = await r.clone().json().catch(() => null); const email = profile?.email || profile?.user?.email; if (typeof email === 'string') window.__yeeagentVerifiedEmail = email; r.clone().text().then(inspectText).catch(() => {}); markAuthOk(); return; }
        } else if (initHost === 'cue.im' || initHost.endsWith('.cue.im') || initHost === 'manus.im' || initHost.endsWith('.manus.im')) {
          const mTok = (document.cookie || '').match(/(?:^|;\s*)(?:cue_session_id|session_id)=([^;]+)/);
          const tok = mTok ? decodeURIComponent(mTok[1]).trim() : '';
          if (!tok) { markAuthInvalid(); return; }
          const r = await origFetch.call(window, 'https://api.manus.im/user.v1.UserService/UserInfo', {
            method: 'POST',
            credentials: 'include',
            cache: 'no-store',
            headers: {
              'Content-Type': 'application/json',
              'Connect-Protocol-Version': '1',
              'x-product-name': 'manus-agents',
              'x-client-type': 'web',
              authorization: 'Bearer ' + tok
            },
            body: '{}'
          });
          if (r && noteRestriction('/user.v1.UserService/UserInfo', r.status, true)) return;
          if (r && r.status === 401) { markAuthInvalid(); return; }
          if (r && r.ok) {
            const j = await r.json().catch(() => null);
            if (j && j.userId) {
              if (typeof j.email === 'string' && j.email.includes('@')) { window.__maamApiEmail = j.email.trim().toLowerCase(); window.__yeeagentVerifiedEmail = window.__maamApiEmail; }
              markAuthOk();
              return;
            }
            markAuthInvalid();
            return;
          }
        } else if (initHost === 'doubao.com' || initHost.endsWith('.doubao.com')) {
          const r = await origFetch.call(window, 'https://www.doubao.com/passport/account/info/v2/?aid=1068172', { credentials: 'include', cache: 'no-store' });
          if (r && noteRestriction('/passport/account/info/v2/', r.status, true)) return;
          if (r && r.status === 401) { markAuthInvalid(); return; }
          if (r && r.ok) {
            const j = await r.json().catch(() => null);
            const uid = j && j.data && j.data.user_id_str ? String(j.data.user_id_str).trim() : '';
            if (j && j.message === 'success' && uid) {
              const nm = String(j.data.screen_name || j.data.name || j.data.mobile || '').trim();
              if (nm) window.__maamApiEmail = nm;
              markAuthOk();
              return;
            }
            markAuthInvalid();
            return;
          }
        }
        authCheck.checkedAt = Date.now();
      } catch (_) { authCheck.checkedAt = Date.now(); } finally { authCheck.inflight = false; }
    };
  } catch (_) {}
})();
"""#

  private static let identityProbeJs = #"""
(() => {
  try {
    const typed = '';
    const host = (location.hostname || '').toLowerCase();
    const path = (location.pathname || '').toLowerCase();
    const isMetaCenter = host === 'accountscenter.meta.com';
    const isPrimary = host === 'muse.ai' || host.endsWith('.muse.ai') || host === 'app.hark.com' || host.endsWith('.hark.com') || host === 'cue.im' || host.endsWith('.cue.im') || host === 'manus.im' || host.endsWith('.manus.im') || host === 'doubao.com' || host.endsWith('.doubao.com');
    const isExtLogin = host === 'meta.com' || host.endsWith('.meta.com') || host === 'facebook.com' || host.endsWith('.facebook.com') || host === 'appleid.apple.com';
    const loginInputs = document.querySelectorAll('input[type="email"], input[type="password"], input[type="tel"], input[autocomplete="one-time-code"], input[autocomplete*="email" i], input[inputmode="email"], input[inputmode="numeric"], input[name*="email" i], input[name*="phone" i], input[name*="code" i], input[name*="otp" i], input[id*="email" i], input[id*="code" i], input[id*="otp" i], input[maxlength="1"], input[maxlength="6"], input[placeholder*="邮箱"], input[placeholder*="手机"], input[placeholder*="验证码"], input[placeholder*="email" i], input[placeholder*="phone" i], input[placeholder*="code" i], input[aria-label*="邮箱"], input[aria-label*="验证码"], input[aria-label*="email" i], input[aria-label*="code" i]');
    const hasLoginInput = Array.from(loginInputs).some((i) => !i.disabled && !i.readOnly && i.getBoundingClientRect().width > 20);
    const activeEl = document.activeElement;
    const hasFocusedInput = Boolean(activeEl && activeEl.tagName === 'INPUT' && !activeEl.disabled && !activeEl.readOnly);
    const hasComposer = Array.from(document.querySelectorAll('textarea, [contenteditable="true"]')).some((el) => !el.disabled && !el.readOnly && el.getBoundingClientRect().width > 100);
    const bodyText = (document.body && document.body.innerText) || '';
    const securityHeading = Array.from(document.querySelectorAll('h1, h2, [role="heading"]'))
      .filter(el => el.getBoundingClientRect().width > 0)
      .some(el => /verify (?:that )?you are (?:a )?human|security check|unusual activity|too many requests|rate limit|安全验证|请验证您是人类|请求过于频繁/i.test(el.innerText || ''));
    const explicitChallenge = securityHeading && (/^\/(?:login|signin|signup|auth|challenge|security|verify|checkpoint)(?:\/|$)/.test(path) ||
      Array.from(document.querySelectorAll('[role="dialog"], [aria-modal="true"]')).some(el =>
        el.getBoundingClientRect().width > 0 && /verify (?:that )?you are (?:a )?human|security check|unusual activity|too many requests|rate limit|安全验证|请验证您是人类|请求过于频繁/i.test(el.innerText || '')));
    if (explicitChallenge || window.__yeeagentRestricted === true) {
      return JSON.stringify({securityPaused: true});
    }
    if (!isPrimary || document.readyState !== 'complete') {
      return JSON.stringify({ auth: false, loggedOut: false, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
    }
    if (host === 'muse.ai' || host.endsWith('.muse.ai')) {
      if (/^\/(?:auth|oauth|sso|callback)(?:\/|$)/.test(path)) return JSON.stringify({auth:false,loggedOut:false});
      const status = window.__maamAuthCheck?.status;
      if (status === 'invalid') return JSON.stringify({auth:false,loggedOut:true});
      if (status !== 'ok') {
        if (typeof window.__maamVerifySession === 'function') window.__maamVerifySession();
        return JSON.stringify({auth:false,loggedOut:false});
      }
    }
    if (host === 'doubao.com' || host.endsWith('.doubao.com')) {
      if (typeof window.__maamVerifySession === 'function') window.__maamVerifySession();
      if (!window.__maamAuthCheck || window.__maamAuthCheck.status === 'unknown') {
        return JSON.stringify({ auth: false, loggedOut: false, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
      }
      if (window.__maamAuthCheck.status === 'invalid') {
        return JSON.stringify({ auth: false, loggedOut: true, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
      }
    }
    if (host === 'cue.im' || host.endsWith('.cue.im')) {
      const hasCueTok = /(?:^|;\s*)(?:cue_session_id|session_id)=[^;]+/.test(document.cookie || '');
      if (path === '/' || path === '') {
        if (!hasCueTok) {
          location.replace('/login?from=desktop&type=signIn&desktopAgents=1&redirectUrl=' + encodeURIComponent('https://cue.im/login-success?desktopAgents=1&agentsScheme=cue'));
          return JSON.stringify({ auth: false, loggedOut: true, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
        }
        location.replace('/login-success?desktopAgents=1&agentsScheme=cue');
        return JSON.stringify({ auth: false, loggedOut: false, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
      }
    }
    if (/^\/(login|signin|signup|auth|sso|verify-phone)(?:\/|$)/.test(path)) {
      return JSON.stringify({ auth: false, loggedOut: true, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
    }
    const isDomLoginSuspected = (!hasComposer && (hasLoginInput || hasFocusedInput)) || (!hasComposer && /登录或创建账户|登录\s*Muse|Log in to Muse|使用其他账户|Use another account|Log in or sign up|Sign in to|登录以继续|通过\s*Google\s*继续|Continue with Google|通过\s*Apple\s*继续|Continue with Apple|Continue with email|使用邮箱继续|输入验证码|验证码|verification code|enter the code|Enter code|check your email|检查你的邮箱|手机号或邮箱/i.test(bodyText));
    if (isDomLoginSuspected) {
      if ((host === 'muse.ai' || host.endsWith('.muse.ai'))) {
        const acMuse = window.__maamAuthCheck;
        if (acMuse && acMuse.status === 'ok') {
        } else if (acMuse && acMuse.status === 'invalid') {
          return JSON.stringify({ auth: false, loggedOut: true, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
        } else {
          if (typeof window.__maamVerifySession === 'function') window.__maamVerifySession(true);
          return JSON.stringify({ auth: false, loggedOut: false, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
        }
      } else {
        return JSON.stringify({ auth: false, loggedOut: true, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
      }
    }
    if (!hasComposer && window.__maamAuthCheck && window.__maamAuthCheck.status === 'invalid') {
      const staleSession = !(hasLoginInput || hasFocusedInput || Boolean(typed));
      return JSON.stringify({ auth: false, loggedOut: true, staleSession, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
    }
    if (!hasComposer && typeof window.__maamVerifySession === 'function') {
      window.__maamVerifySession();
    }
    if (!hasComposer && (!window.__maamAuthCheck || window.__maamAuthCheck.status !== 'ok')) {
      return JSON.stringify({ auth: false, loggedOut: false, staleSession: false, typed, email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
    }
    let detail = window.__maamQuotaDetail || null;
    if (!detail) {
      try { detail = JSON.parse(localStorage.getItem('__maam_cached_quota_detail_v2__') || 'null'); } catch (_) {}
    }
    let quotaText = (detail && (detail.planValue || detail.planLabel)) || (window.__maamQuota && window.__maamQuota.text) || '';
    let quotaPct = detail && typeof detail.planUsedPercent === 'number' ? Math.max(0, 100 - detail.planUsedPercent) : (window.__maamQuota ? window.__maamQuota.pct : null);
    const displayHint = (host === 'muse.ai' || host === 'www.muse.ai') && !window.__yeeagentVerifiedEmail
      ? window.__yeeMuseLabel?.() || '' : '';
    const foundEmail = window.__maamApiEmail || '';
    return JSON.stringify({ auth: true, loggedOut: false, staleSession: false, typed, displayHint, email: foundEmail, verifiedEmail: window.__yeeagentVerifiedEmail || '', avatar: '', quotaText, quotaPct, quotaDetail: detail });
  } catch (_) {
    return JSON.stringify({ auth: false, loggedOut: false, staleSession: false, typed: '', email: '', avatar: '', quotaText: '', quotaPct: null, quotaDetail: null });
  }
})();
"""#
}

@available(iOS 14.5, *)
extension AccountWebViewController: WKDownloadDelegate {
  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    guard ownsView(webView), !securityPaused else { download.cancel(nil); return }
    download.delegate = self
    activeDownloads[ObjectIdentifier(download)] = (download: download, file: nil, hintName: nil, mimeType: nil)
    if webView === popupWebView && !popupCommitted {
      closePopupWebView()
    }
  }

  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    guard ownsView(webView), !securityPaused else { download.cancel(nil); return }
    download.delegate = self
    activeDownloads[ObjectIdentifier(download)] = (download: download, file: nil, hintName: nil, mimeType: nil)
    if webView === popupWebView && !popupCommitted {
      closePopupWebView()
    }
  }

  func download(
    _ download: WKDownload,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void
  ) {
    let scheme = request.url?.scheme?.lowercased() ?? ""
    decisionHandler(scheme == "https" ? .allow : .cancel)
  }

  func download(
    _ download: WKDownload,
    decideDestinationUsing response: URLResponse,
    suggestedFilename: String,
    completionHandler: @escaping (URL?) -> Void
  ) {
    guard let existing = activeDownloads[ObjectIdentifier(download)] else { completionHandler(nil); return }
    let preferredName = (existing.hintName?.isEmpty == false)
      ? existing.hintName
      : (suggestedFilename.isEmpty ? response.suggestedFilename : suggestedFilename)
    let filename = Self.sanitizeDownloadFilename(preferredName, mimeType: response.mimeType)
    let temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "maam-download-\(UUID().uuidString)", isDirectory: true
    )
    do {
      try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: false)
      let file = temporaryDirectory.appendingPathComponent(filename, isDirectory: false)
      activeDownloads[ObjectIdentifier(download)] = (
        download: download,
        file: file,
        hintName: existing.hintName,
        mimeType: response.mimeType
      )
      completionHandler(file)
    } catch {
      activeDownloads.removeValue(forKey: ObjectIdentifier(download))
      completionHandler(nil)
      showDownloadFailure(error)
    }
  }

  func downloadDidFinish(_ download: WKDownload) {
    guard let entry = activeDownloads.removeValue(forKey: ObjectIdentifier(download)),
          let file = entry.file else { return }
    let filename = file.lastPathComponent
    let mimeType = entry.mimeType
    let spec = currentSpec
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      self?.persistDownloadedTempFile(file, suggestedName: filename, mimeType: mimeType, spec: spec)
    }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    guard let entry = activeDownloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
    if let file = entry.file {
      try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
    let nsErr = error as NSError
    if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
      return
    }
    showDownloadFailure(error)
  }
}
