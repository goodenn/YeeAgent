import UIKit
import WebKit

@main
class Preview: UIResponder, UIApplicationDelegate, WKNavigationDelegate {
  var window: UIWindow?
  let web = WKWebView()
  let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  var index = 0
  var tasks: [String] = []
  var keyboardY: CGFloat = 0
  func save(_ s: String, _ name: String) {
    try? s.write(to: output.appendingPathComponent(name), atomically: true, encoding: .utf8)
  }
  func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    let w = UIWindow(frame: UIScreen.main.bounds)
    window = w
    let controller = UIViewController()
    controller.view = web
    web.scrollView.contentInsetAdjustmentBehavior = .never
    w.rootViewController = controller
    w.makeKeyAndVisible()
    web.navigationDelegate = self
    NotificationCenter.default.addObserver(self, selector: #selector(change(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object:nil)
    let url = Bundle.main.url(forResource:"index",withExtension:"html")!
    web.loadFileURL(url, allowingReadAccessTo:url.deletingLastPathComponent())
    return true
  }
  @objc func change(_ n: Notification) {
    guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {return}
    let frame = UIScreen.main.coordinateSpace.convert(end, to:web)
    keyboardY = min(web.bounds.height,frame.minY)
    let ratio = frame.height > 64 && keyboardY < web.bounds.height ? keyboardY/web.bounds.width : 0
    web.evaluateJavaScript("window.dispatchEvent(new CustomEvent('yee-keyboard',{detail: \(ratio)}))")
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    web.evaluateJavaScript("installKeyboard();window.pages") { result,error in
      guard let pages = result as? [String] else { self.save(String(describing:error),"error");return }
      self.tasks = pages + ["dot-focus","muse-chat-focus","room-focus","add-focus","muse-focus"]
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.step() }
    }
  }
  func step() {
    if index >= tasks.count {save("complete","done");return}
    let task = tasks[index]
    let page = task.replacingOccurrences(of:"-focus",with:"")
    let key = task.replacingOccurrences(of:":",with:"-")
    var js = "preview('\(page)','zh-CN','light'); document.querySelectorAll('img[src^=\"/logos/\"]').forEach(el=>el.src=el.getAttribute('src').slice(1));"
    if task.hasSuffix("-focus") { js += "document.querySelector('.group-input-row textarea,.ios-account-fields input').focus();"}
    if task == "muse-focus" {
      js = """
      document.body.innerHTML='<style>body{margin:0;background:#fafafa}#fixture{position:absolute;left:12px;right:12px;height:58px;display:flex;align-items:center;background:white;border-radius:30px;z-index:2}#fixture button{font-size:20px;width:54px;border:0;background:none}#fixture textarea{font-size:16px;flex:1;border:none;outline:none}nav{height:60px;width:100%;display:flex;position:absolute;justify-content:space-around}</style><div id="fixture"><button>＋</button><textarea id="mock" rows="1" placeholder="消息"></textarea><button>↑</button></div><nav><button>●</button><button>◆</button><button>☰</button></nav>';
      document.getElementById('mock').focus();
      function positionFixture(){
        const bottom=visualViewport.height+visualViewport.offsetTop;
        document.getElementById('fixture').style.top=(bottom-158)+'px';
        document.querySelector('nav').style.top=(bottom-110)+'px';
      }
      visualViewport.addEventListener('resize',positionFixture);
      positionFixture();
      """
    }
    web.evaluateJavaScript(js) { _,err in
      if task == "muse-focus", let file = Bundle.main.url(forResource:"muse", withExtension:"js"), let script = try? String(contentsOf:file, encoding:.utf8) {
        self.web.evaluateJavaScript(script, in:nil, in:.defaultClient, completionHandler:nil)
      }
      if let e = err { self.save(e.localizedDescription,key+".err") }
      DispatchQueue.main.asyncAfter(deadline:.now() + (task.hasSuffix("-focus") ? 1.3 : 0.32)) {
        self.web.evaluateJavaScript("""
        JSON.stringify([innerWidth,innerHeight,visualViewport.height,visualViewport.offsetTop,document.activeElement.id,...Array.from(document.querySelectorAll('#fixture, .group-input-row, .group-input-row textarea, .group-send-btn, .ios-account-fields input:first-child')).map(el=>[el.className,el.getBoundingClientRect().top,el.getBoundingClientRect().bottom])])
        """) { data,_ in
          self.save("keyboard=\(self.keyboardY) "+(data as? String ?? ""),key+".txt")
          self.web.takeSnapshot(with:nil) { image,_ in
            try? image?.pngData()?.write(to:self.output.appendingPathComponent(key+".png"))
            self.index += 1
            self.step()
          }
        }
      }
    }
  }
}
