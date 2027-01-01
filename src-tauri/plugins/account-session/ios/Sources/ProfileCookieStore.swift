import Foundation
import WebKit

/// Keep the actual WebKit session alive across view dismissal, warm-page
/// eviction and protocol reads. Never cache a Cookie header or restore a
/// snapshot on iOS 17. Only a page open / import may create a new profile.
@available(iOS 17.0, macOS 14.0, *)
@MainActor
enum ProfileCookieStore {
  private static var sessions: [UUID: WKWebsiteDataStore] = [:]

  static func open(_ id: UUID, retainSession: Bool) -> WKWebsiteDataStore {
    if let live = sessions[id] { return live }
    let store = WKWebsiteDataStore(forIdentifier: id)
    if retainSession && store.identifier == id && store.isPersistent {
      sessions[id] = store
    }
    return store
  }

  /// Called on the serial cookie queue after closing active and parked pages.
  static func release(_ id: UUID) { sessions[id] = nil }

  /// The caller serializes import, deletion, copy and export. Recheck permission
  /// at every asynchronous boundary because safety pauses bypass that queue.
  static func read(_ id: UUID, muse: Bool, includeSubdomains: Bool = false, allowed: @escaping () -> Bool,
                   completion: @escaping ([HTTPCookie]?, String?) -> Void) {
    let request = Reader(id, muse: muse, includeSubdomains: includeSubdomains, allowed: allowed, completion: completion)
    request.start()
  }

  @MainActor
  private final class Reader: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    let id: UUID
    let muse: Bool
    let includeSubdomains: Bool
    let allowed: () -> Bool
    var completion: (([HTTPCookie]?, String?) -> Void)?
    var store: WKWebsiteDataStore?
    var primer: WKWebView?
    var deadline: Timer?
    var generation = 0
    var attempts = 0
    var primed = false

    init(_ id: UUID, muse: Bool, includeSubdomains: Bool, allowed: @escaping () -> Bool,
         completion: @escaping ([HTTPCookie]?, String?) -> Void) {
      self.id = id
      self.muse = muse
      self.includeSubdomains = includeSubdomains
      self.allowed = allowed
      self.completion = completion
      super.init()
    }

    func start() {
      // A timer holds this object (delegate references are weak) until a
      // single finish. A stalled WebKit callback must not block other accounts.
      deadline = Timer.scheduledTimer(timeInterval: 4, target: self,
        selector: #selector(expired(_:)), userInfo: nil, repeats: false)
      guard canRead() else { return }
      if let live = ProfileCookieStore.sessions[id] {
        attach(live)
        return
      }
      WKWebsiteDataStore.fetchAllDataStoreIdentifiers { [weak self] ids in
        guard let self, self.canRead() else { return }
        // A page may have appeared while enumerating stores on disk.
        guard ids.contains(self.id) || ProfileCookieStore.sessions[self.id] != nil else {
          self.finish(nil, "Profile not found")
          return
        }
        self.attach(ProfileCookieStore.open(self.id, retainSession: self.muse))
      }
    }

    @objc private func expired(_ timer: Timer) { finish(nil, "Profile read timed out") }

    private func canRead() -> Bool {
      guard completion != nil else { return false }
      guard allowed() else { finish(nil, "Profile paused"); return false }
      if let store, !store.isPersistent || store.identifier != id ||
          (muse && ProfileCookieStore.sessions[id] !== store) {
        finish(nil, "Profile changed")
        return false
      }
      return true
    }

    private func attach(_ live: WKWebsiteDataStore) {
      store = live
      guard canRead() else { return }
      if muse { live.httpCookieStore.add(self) }
      sample()
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
      if cookieStore === store?.httpCookieStore { generation += 1 }
    }

    private func sample() {
      guard canRead(), let store else { return }
      guard attempts < 4 else { finish(nil, "Profile changing"); return }
      attempts += 1
      let before = generation
      store.httpCookieStore.getAllCookies { [weak self] cookies in
        guard let self, self.canRead() else { return }
        if self.generation != before { self.sample(); return }
        guard self.muse else { self.finish(cookies, nil); return }
        // Login redirects can leave cookies from unrelated domains. They
        // neither confirm a Muse session nor belong in a Muse request.
        let now = Date()
        let current = cookies.filter { cookie in
          let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
          return (domain == "muse.ai" || (self.includeSubdomains && domain.hasSuffix(".muse.ai"))) &&
            !cookie.name.isEmpty && !cookie.value.isEmpty && (cookie.expiresDate.map { $0 > now } ?? true)
        }
        if !current.isEmpty || self.primed {
          self.finish(current, nil)
        } else {
          self.activateSession()
        }
      }
    }

    /// A cold store can have no page/process attached. Bind one local, inert
    /// document to this very store and wait for navigation before re-reading.
    /// No traffic to the provider, no user scripts, no copied session data.
    private func activateSession() {
      guard canRead(), let store else { return }
      primed = true
      let config = WKWebViewConfiguration()
      config.websiteDataStore = store
      config.defaultWebpagePreferences.allowsContentJavaScript = false
      let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
      primer = page
      page.navigationDelegate = self
      page.loadHTMLString("<!doctype html><title></title>", baseURL: nil)
    }

    private func resample(_ view: WKWebView) {
      guard primer === view, canRead() else { return }
      view.navigationDelegate = nil
      // A local navigation can finish before the cold network store is ready.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.sample() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { resample(webView) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { resample(webView) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) { resample(webView) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { resample(webView) }

    private func finish(_ cookies: [HTTPCookie]?, _ error: String?) {
      guard let callback = completion else { return }
      completion = nil
      deadline?.invalidate()
      deadline = nil
      if muse { store?.httpCookieStore.remove(self) }
      primer?.navigationDelegate = nil
      primer?.stopLoading()
      primer = nil
      store = nil
      callback(cookies, error)
    }
  }
}
