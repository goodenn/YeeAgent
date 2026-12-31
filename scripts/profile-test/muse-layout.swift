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
    let css = try String(contentsOfFile: "src/styles.css", encoding: .utf8)
    let encoded = String(decoding: try JSONEncoder().encode(css), as: UTF8.self)
    let settings = """
      (() => {
        const style=document.createElement("style");
        style.textContent=\(encoded);
        document.head.appendChild(style);
        const root=document.documentElement;
        root.dataset.platform="ios";
        root.style.setProperty("--ios-action","#196858");
        root.style.setProperty("--ios-on-action","#fff");
        document.body.innerHTML='<div class="wx-mobile"><div class="yee-direct-ios"><div class="group-input-row"><button id="cue-direct-send-btn">↑</button></div><div class="group-messages"></div></div></div>';
        const send=document.querySelector("button"), list=document.querySelector(".group-messages");
        const before=getComputedStyle(send).backgroundColor;
        const normal=getComputedStyle(list).rowGap;
        root.dataset.density="compact";
        root.style.setProperty("--ios-action","#ff0000");
        return [before,getComputedStyle(send).backgroundColor,normal,getComputedStyle(list).rowGap].join("|");
      })()
    """
    let appearance = try await web.evaluateJavaScript(settings)
    print("Computed CSS", appearance as Any)
    guard let value = appearance as? String, value.hasPrefix("rgb(25, 104, 88)|rgb(255, 0, 0)|"), value.hasSuffix("|6px"),
          !value.hasSuffix("|6px|6px") else { fatalError("Manager controls ignored preferences") }
    print("PASS WebKit computed accent and density")
    let menuTest = """
      (() => {
        document.body.innerHTML='<div class="wx-mobile"><div class="yee-direct-ios"><div class="wx-mob-chat-header dot-header"><div class="cue-direct-actions"><details open class="yee-chat-menu"><summary class="wx-hdr-btn">...</summary><div class="yee-chat-tools"><button>搜索</button></div></details></div></div><div class="wx-mob-group-header"><button class="wx-hdr-btn icon-only">...</button></div></div></div>';
        return ["light","dark"].every(theme=>{
          document.documentElement.dataset.theme=theme;
          const panel=getComputedStyle(document.querySelector('.yee-chat-tools'));
          return panel.backgroundColor.startsWith('rgb(') && panel.opacity==='1' &&
            [...document.querySelectorAll('.wx-hdr-btn')].every(btn=>getComputedStyle(btn).borderTopWidth==='0px' && btn.getBoundingClientRect().height>=44);
        });
      })()
    """
    let menuOK = try await web.evaluateJavaScript(menuTest)
    guard menuOK as? Bool == true else { fatalError("Menu is translucent or trigger is boxed") }
    print("PASS opaque light/dark menus and unboxed 44pt targets")
    host.orderOut(nil)
  }
}
