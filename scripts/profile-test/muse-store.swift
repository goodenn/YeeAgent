// Runs only in a macOS WebKit test process, against randomly generated
// temporary stores. No HTTP requests or existing app profiles.
import AppKit
import WebKit

@available(macOS 14.0, *)
@MainActor
enum MuseStoreTests {
  static func read(_ id: UUID, includeSubdomains: Bool = false, allowed: @escaping () -> Bool = { true }) async -> ([HTTPCookie]?, String?) {
    await withCheckedContinuation { continuation in
      ProfileCookieStore.read(id, muse: true, includeSubdomains: includeSubdomains, allowed: allowed) { cookies, error in
        continuation.resume(returning: (cookies, error))
      }
    }
  }

  static func seed(_ id: UUID, value: String, domain: String = "muse.ai") async {
    let store = ProfileCookieStore.open(id, retainSession: true)
    precondition(store.isPersistent && store.identifier == id)
    let cookie = HTTPCookie(properties: [.domain: domain, .name: "fixture", .value: value,
                                          .path: "/", .secure: "TRUE", .discard: "TRUE"])!
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      store.httpCookieStore.setCookie(cookie) { continuation.resume() }
    }
  }

  static func clear(_ id: UUID, _ cookie: HTTPCookie) async {
    let live = ProfileCookieStore.open(id, retainSession: true)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      live.httpCookieStore.delete(cookie) { continuation.resume() }
    }
  }

  static func remove(_ id: UUID) async throws {
    ProfileCookieStore.release(id)
    try await Task.sleep(nanoseconds: 250_000_000)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      ProfileStorePurge.remove(id) { error in
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume() }
      }
    }
  }

  static func run() async throws {
    let a = UUID(), b = UUID()
    let missing = await read(a)
    precondition(missing.0 == nil && missing.1 == "Profile not found")
    try autoreleasepool {
      let config = WKWebViewConfiguration()
      let session = ProfileCookieStore.open(a, retainSession: true)
      config.websiteDataStore = session
      let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 430, height: 827), configuration: config)
      guard page.configuration.websiteDataStore.identifier == a,
            session === ProfileCookieStore.open(a, retainSession: true) else {
        throw NSError(domain: "Fixture.ProfileReuse", code: 1)
      }
    }
    await seed(a, value: "A")
    await seed(b, value: "B")
    await seed(a, value: "foreign", domain: "fixture.invalid")
    await seed(a, value: "subdomain", domain: "www.muse.ai")
    for (id, expected) in [(a, "A"), (b, "B"), (a, "A")] {
      let response = await read(id)
      precondition(response.1 == nil && response.0?.map({ $0.value }) == [expected])
    }
    let exported = await read(a, includeSubdomains: true)
    precondition(exported.0?.map({ $0.value }).sorted() == ["A", "subdomain"])
    var reads = 0
    let paused = await read(a) { reads += 1; return reads < 3 }
    precondition(paused.0 == nil && paused.1 == "Profile paused")
    await seed(a, value: "fresh")
    let rotated = await read(a)
    precondition(rotated.0?.first?.value == "fresh")
    await clear(a, rotated.0!.first!)
    let empty = await read(a)
    precondition(empty.1 == nil && empty.0?.isEmpty == true)
    try await remove(a)
    let afterDelete = await read(a)
    precondition(afterDelete.0 == nil && afterDelete.1 == "Profile not found")
    let untouched = await read(b)
    precondition(untouched.0?.first?.value == "B")
    try await remove(b)
    print("PASS native profile reuse, A/B, unrelated origin, pause, rotation, logout, deletion")
  }
}
