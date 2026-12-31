import AppKit
import WebKit

@main
struct MuseLayoutTest {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 430, height: 827)
    let host = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    let web = WKWebView(frame: frame)
    host.contentView = web
    host.orderFrontRegardless()
    let raw = try String(contentsOfFile: "src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift", encoding: .utf8)
    let js = raw.components(separatedBy: "let museKeyboardScript = #\"\"\"")[1].components(separatedBy: "\"\"\"#")[0]
    web.loadHTMLString("<body></body>", baseURL: nil)
    for _ in 0..<100 {
      try await Task.sleep(nanoseconds: 50_000_000)
      if !web.isLoading { break }
    }
    let setup = """
      document.body.innerHTML = '<div id="dock" style="position:absolute;left:12px;width:406px;height:58px;top:264px;display:flex;align-items:center"><button>+</button><input placeholder="消息" style="flex:1;height:32px"><button>Mic</button></div><div id="tabs" style="position:absolute;left:0;top:305px;height:48px;width:430px;display:flex;justify-content:space-around;align-items:center">'+
        '<div><svg width="22" height="22"></svg></div>'.repeat(6)+'</div>';
      document.querySelector('input').focus();
      ((location)=>{\(js)})(new URL("https://www.muse.ai/"));
      window.yeeMuseKeyboard(422);
      true
    """
    _ = try await web.evaluateJavaScript(setup)
    try await Task.sleep(nanoseconds: 650_000_000)
    let check = """
      [document.activeElement.tagName, Math.round(422-document.getElementById('dock').getBoundingClientRect().bottom),getComputedStyle(document.getElementById('tabs')).visibility].join(':')
    """
    let result = try await web.evaluateJavaScript(check)
    print("Muse keyboard fixture", result as Any)
    guard result as? String == "INPUT:7:hidden" else { fatalError("Incorrect keyboard gap") }
    _ = try await web.evaluateJavaScript("window.yeeMuseKeyboard(0);true")
    try await Task.sleep(nanoseconds: 550_000_000)
    let restored = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('tabs')).visibility")
    guard restored as? String == "visible" else { fatalError("Tabs not restored") }
    print("PASS WKWebView keyboard gap and restore")
    host.orderOut(nil)
  }
}
