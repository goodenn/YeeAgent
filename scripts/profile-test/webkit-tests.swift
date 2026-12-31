import AppKit
import Foundation
import WebKit

enum TestFailure: Error { case timeout, page, assertion(String) }

func waitFor<T>(_ start: (@escaping (Result<T, Error>) -> Void) -> Void) throws -> T {
  var result: Result<T, Error>?
  start { result = $0 }
  let deadline = Date().addingTimeInterval(30)
  while result == nil && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
  }
  guard let result else { throw TestFailure.timeout }
  return try result.get()
}

final class Loader: NSObject, WKNavigationDelegate {
  var completion: ((Result<Void, Error>) -> Void)?
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    completion?(.success(())); completion = nil
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    completion?(.failure(error)); completion = nil
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    completion?(.failure(error)); completion = nil
  }
}

@available(macOS 14.0, *)
func makeProfile(_ id: UUID, url: URL) throws -> WKWebView {
  let config = WKWebViewConfiguration()
  config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
  let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
  guard config.websiteDataStore.identifier == id, config.websiteDataStore.isPersistent else {
    throw TestFailure.assertion("Test attempted to use unexpected or non-persistent store")
  }
  let loader = Loader()
  view.navigationDelegate = loader
  let _: Void = try waitFor { callback in
    loader.completion = callback
    view.load(URLRequest(url: url))
  }
  view.navigationDelegate = nil
  return view
}

func read(_ view: WKWebView, action: String = "return await readProfile()") throws -> [String: String] {
  let value: Any = try waitFor { callback in
    view.callAsyncJavaScript(action, arguments: [:], in: nil, in: .page, completionHandler: callback)
  }
  guard let fields = value as? [String: String] else { throw TestFailure.assertion("Unexpected test data") }
  return fields
}

func assertProfile(_ value: [String: String], _ expected: String, _ stage: String) throws {
  let detail = "\(stage): expected \(expected.debugDescription), observed \(value)"
  FileHandle.standardError.write(Data((detail + "\n").utf8))
  guard value == ["cookie": expected, "local": expected, "indexed": expected] else {
    throw TestFailure.assertion(detail)
  }
}

@available(macOS 14.0, *)
func remove(_ id: UUID) throws {
  let _: Void = try waitFor { callback in
    ProfileStorePurge.remove(id) { error in
      if let error { callback(.failure(error)) } else { callback(.success(())) }
    }
  }
}

// Exercise the real stylesheet with a narrow viewport in WebKit, using only dummy data.
func testMobileLayout() throws {
  let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
  let fixture = root.appendingPathComponent("scripts/profile-test/mobile-layout-fixture.html")
  for width in [320, 375, 393, 430, 820] {
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 900))
    let loader = Loader()
    view.navigationDelegate = loader
    let _: Void = try waitFor { callback in
      loader.completion = callback
      view.loadFileURL(fixture, allowingReadAccessTo: root)
    }
    let result: Any = try waitFor { callback in
      view.callAsyncJavaScript("return document.querySelector('#result').textContent", arguments: [:], in: nil, in: .page, completionHandler: callback)
    }
    let observed = result as? String ?? ""
    guard observed == "PASS layout \(width)" else { throw TestFailure.assertion("Mobile layout \(width): \(observed)") }
    FileHandle.standardError.write(Data((observed + "\n").utf8))
  }
}

@main
struct WebKitTests {
  static func main() throws {
    _ = NSApplication.shared
    try testMobileLayout()
    let origin = URL(string: "http://127.0.0.1:8765/")!
    let a = UUID(), b = UUID()
    defer { try? remove(a); try? remove(b) }
    try autoreleasepool {
      let av = try makeProfile(a, url: origin)
      try assertProfile(read(av), "", "A fresh")
      try assertProfile(read(av, action: "return await writeProfile('A')"), "A", "A write")
      let bv = try makeProfile(b, url: origin)
      try assertProfile(read(bv), "", "B fresh")
      try assertProfile(read(bv, action: "return await writeProfile('B')"), "B", "B write")
      try assertProfile(read(av), "A", "A after B write")
      try assertProfile(read(bv), "B", "B after A read")
      let popup = try makeProfile(a, url: origin.appendingPathComponent("popup"))
      try assertProfile(read(popup), "A", "same profile second page")
      // WebKit saves persistent cookies asynchronously. Allow the network process
      // time to persist the website-written cookies before releasing any views.
      RunLoop.main.run(until: Date().addingTimeInterval(10))
    }
    try autoreleasepool {
      let reopened = try makeProfile(a, url: origin)
      try assertProfile(read(reopened), "A", "A reopened")
      let reopenedB = try makeProfile(b, url: origin)
      try assertProfile(read(reopenedB), "B", "B reopened before A deletion")
    }
    // Make sure no WKWebView still retains a before requesting removal.
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    try remove(a)
    try autoreleasepool {
      let reopenedA = try makeProfile(a, url: origin)
      let reopenedB = try makeProfile(b, url: origin)
      try assertProfile(read(reopenedA), "", "A deleted and reopened")
      try assertProfile(read(reopenedB), "B", "B preserved after A deletion")
    }
    print("PASS: WebKit macOS dummy A/B storage, same-profile page, reopen, delete A and retain B")
  }
}
