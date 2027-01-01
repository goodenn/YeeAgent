import AppKit
import WebKit

@MainActor
private final class LayoutPageLoader: NSObject, WKNavigationDelegate {
  private var pending: CheckedContinuation<Void, Error>?

  func load(in web: WKWebView) async throws {
    web.navigationDelegate = self
    defer { web.navigationDelegate = nil; pending = nil }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      pending = continuation
      web.loadHTMLString("<body></body>", baseURL: nil)
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    pending?.resume()
    pending = nil
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    pending?.resume(throwing: error)
    pending = nil
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    pending?.resume(throwing: error)
    pending = nil
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    fatalError("WebKit terminated while loading the layout fixture")
  }
}

@main
struct MuseLayoutTest {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 430, height: 827)
    let host = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    // Initialize WebKit before enumerating stores without opening a profile UUID.
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: frame, configuration: config)
    host.contentView = web
    host.orderFrontRegardless()
    try await LayoutPageLoader().load(in: web)
    FileHandle.standardError.write(Data("yee-layout: WebKit ready; starting profile tests\n".utf8))
    try await MuseStoreTests.run()
    FileHandle.standardError.write(Data("yee-layout: profiles passed; starting layout checks\n".utf8))
    let raw = try String(contentsOfFile: "src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift", encoding: .utf8)
    let js = raw.components(separatedBy: "let museKeyboardScript = #\"\"\"")[1].components(separatedBy: "\"\"\"#")[0]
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
    // Mirror the 430 × 422 visible area and 100-point gap. No button,
    // textarea, nav, SVG or ARIA landmarks on the navigation strip.
    host.setContentSize(NSSize(width: 430, height: 422))
    let plain = """
      document.body.innerHTML = '<footer style="position:fixed;bottom:0;height:158px;left:0;right:0;overflow:hidden">'+
        '<div id="pill" style="display:flex;margin:auto;width:406px;height:58px;align-items:center;border-radius:29px">'+
        '<div style="width:52px">+</div><div contenteditable="true" style="flex:1;min-height:22px">test</div><div style="width:52px">M</div></div>'+
        '<div id="band" style="display:flex;margin-top:14px;height:86px">'+
        '<div style="flex:1">·</div>'.repeat(6)+'</div></footer>';
      document.querySelector('[contenteditable]').focus();
      window.yeeMuseKeyboard(422,430);
      true
    """
    _ = try await web.evaluateJavaScript(plain)
    try await Task.sleep(nanoseconds: 500_000_000)
    let checkPlain = """
      (() => {
        const field=document.querySelector('[contenteditable]');
        const r=field.getBoundingClientRect();
        return Math.abs(document.getElementById('pill').getBoundingClientRect().bottom-415)<1 &&
          document.elementFromPoint(r.left+10,r.top+6)===field && document.activeElement===field &&
          getComputedStyle(document.getElementById('band')).visibility==="hidden";
      })()
    """
    let hit = try await web.evaluateJavaScript(checkPlain)
    guard hit as? Bool == true else { fatalError("Div-only composer not docked or not hittable") }
    _ = try await web.evaluateJavaScript("document.activeElement.blur();window.yeeMuseKeyboard(0,430);true")
    try await Task.sleep(nanoseconds: 400_000_000)
    let band = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('band')).visibility")
    guard band as? String == "visible" else { fatalError("Navigation did not return") }
    print("PASS div-only navigation, editable hit target and restoration")
    // Independent grid cells: the buttons align with the last line, not
    // the center of the editor. All three must move by the same distance.
    let multiline = """
      document.body.innerHTML='<button style="position:absolute;left:16px;top:276px;width:44px;height:44px">+</button>'+
        '<textarea style="position:absolute;left:65px;top:80px;box-sizing:border-box;width:300px;height:240px"></textarea>'+
        '<button style="position:absolute;left:370px;top:276px;width:44px;height:44px">Send</button>';
      document.querySelector('textarea').focus();
      window.yeeMuseKeyboard(422,430);
      true
    """
    _ = try await web.evaluateJavaScript(multiline)
    try await Task.sleep(nanoseconds: 500_000_000)
    let aligned = try await web.evaluateJavaScript("[...document.querySelectorAll('textarea,button')].every(el => Math.abs(el.getBoundingClientRect().bottom-415)<1)")
    guard aligned as? Bool == true else { fatalError("Multiline editor and side buttons separated") }
    _ = try await web.evaluateJavaScript("document.activeElement.blur();window.yeeMuseKeyboard(0,430);true")
    host.setContentSize(frame.size)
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
    let account = """
      document.body.innerHTML='<div class="wx-mobile"><div class="wx-mob-chat-list"><div class="wx-chat-row wx-mob-chat-row" data-switch-uuid="test">'+
        '<div class="wx-chat-avatar"></div><div class="wx-chat-body"><div class="wx-chat-top">'+
        '<span class="wx-chat-name">'+'long-alias'.repeat(8)+'</span><span class="wx-chat-time">07:53</span></div>'+
        '<div class="wx-chat-sub"><span class="wx-chat-preview">'+'content'.repeat(20)+'</span><span class="wx-chat-sub-ops">pin</span></div>'+
        '<div class="yee-account-meta"><span class="wx-brand-tag">Dot</span><div class="wx-quota-strip"><span class="wx-quota-text">Credits 4021.7682975000</span></div></div></div>'+
        '<button class="mob-drag-handle"></button></div></div></div>';
      true
    """
    _ = try await web.evaluateJavaScript(account)
    let verify = """
      (() => {
        const rect=name=>document.querySelector('.'+name).getBoundingClientRect();
        return [320,375,430].every(width=>{
          document.querySelector('.wx-mobile').style.cssText='position:static;width:'+width+'px';
          return rect('wx-chat-avatar').right<=rect('wx-chat-name').left &&
            rect('wx-chat-name').right<=rect('wx-chat-time').left &&
            rect('wx-chat-name').bottom<=rect('wx-chat-preview').top &&
            rect('wx-chat-preview').bottom<=rect('yee-account-meta').top &&
            rect('wx-chat-body').right<=rect('mob-drag-handle').left &&
            rect('yee-account-meta').bottom<=rect('wx-mob-chat-row').bottom &&
            getComputedStyle(document.querySelector('.wx-mob-chat-row')).boxShadow==='none';
        });
      })()
    """
    let accountOK = try await web.evaluateJavaScript(verify)
    guard accountOK as? Bool == true else { fatalError("Account list overlap") }
    print("PASS 320/375/430 account layout")
    host.orderOut(nil)
  }
}
