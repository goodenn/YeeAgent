"""Offline WK composer geometry regression; intercept every navigation locally."""
from pathlib import Path
from playwright.sync_api import sync_playwright
import os,shutil
script=Path('src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift').read_text().split('let museKeyboardScript = #"""')[1].split('"""#')[0]
html="""<!doctype html><meta charset=utf-8><style>*{box-sizing:border-box}body{background:#fafafa;margin:0;font:14px system-ui}section{padding:18px;color:#555}#bar{background:white;display:flex;align-items:center;border-radius:30px;box-shadow:0 2px 16px #0001;height:58px;position:fixed;left:12px;right:12px;top:264px;z-index:1}button,textarea{border:0;background:none;font:inherit}button{width:50px;font-size:22px}textarea{flex:1;resize:none;outline:none}nav{display:flex;justify-content:space-evenly;position:fixed;top:315px;width:100%;height:50px}aside{position:absolute;top:422px;bottom:0;width:100%;background:#e6e9ed;color:#666;text-align:center;padding:20px}</style><section>本地键盘布局测试 · 无真实会话</section><div id=bar><button>＋</button><textarea rows=1 placeholder=消息></textarea><button>◎</button></div><nav><button>●</button><button>◇</button><button>☰</button></nav><aside>模拟键盘区域</aside>"""
with sync_playwright() as pw:
 b=pw.chromium.launch(executable_path=shutil.which('chromium'),args=['--disable-gpu'])
 p=b.new_page(viewport=dict(width=430,height=827))
 p.route('**/*',lambda r:r.fulfill(content_type='text/html',body=html))
 p.goto('https://fixture.invalid')
 p.add_script_tag(content=script)
 assert p.evaluate('typeof yeeMuseKeyboard')=='undefined'
 p.add_script_tag(content=script.replace("'www.muse.ai','muse.ai'","'fixture.invalid'"))
 p.focus('textarea')
 def save(name):
  if os.getenv('OUT'):p.screenshot(path=os.environ['OUT']+'/'+name+'.png')
 save('before')
 for start,expected in [(264,415),(350,415),(100,158)]:
  p.evaluate('y=>{bar.style.top=y+"px";yeeMuseKeyboard(422)}',start)
  p.wait_for_timeout(440)
  assert abs(p.evaluate('bar.getBoundingClientRect().bottom')-expected)<1
  if start==264:
   assert p.evaluate("getComputedStyle(document.querySelector('nav')).visibility")=='hidden'
   save('after')
 p.evaluate('bar.style.top="264px";yeeMuseKeyboard(422)')
 p.wait_for_timeout(120)
 p.evaluate('document.activeElement.blur()')
 p.wait_for_timeout(100)
 assert p.evaluate('bar.getBoundingClientRect().bottom===415')
 p.evaluate('yeeMuseKeyboard(0)')
 p.wait_for_timeout(100)
 assert p.evaluate("bar.style.translate==='' && document.querySelector('nav').style.visibility===''")
 p.evaluate("""()=>{
   const clip=document.createElement('div');clip.id='clip';
   clip.style.cssText="position:fixed;top:264px;left:0;width:100%;height:58px;overflow:hidden";
   document.body.append(clip);clip.append(bar);
   bar.style.cssText="position:absolute;top:0";
   bar.innerHTML='<div><svg width="40" height="20"></svg></div><div style="flex:1;height:22px" role="textbox" contenteditable></div><div><svg width="40" height="20"></svg></div>';
   document.querySelector('nav').innerHTML='<svg width="30"></svg>'.repeat(6);
   document.querySelector('[role=textbox]').focus();yeeMuseKeyboard(422)
 }""")
 p.wait_for_timeout(450)
 assert p.evaluate('bar.getBoundingClientRect().bottom===415 && document.querySelector("nav").style.visibility==="hidden"')
 p.evaluate("yeeMuseKeyboard(380)")
 p.wait_for_timeout(120)
 assert p.evaluate('bar.getBoundingClientRect().bottom===373')
 p.evaluate("document.activeElement.blur();yeeMuseKeyboard(0)")
 p.wait_for_timeout(120)
 assert p.evaluate("clip.style.translate==='' && document.querySelector('nav').style.visibility===''")
 p.evaluate("bar.setAttribute('role','dialog');document.querySelector('[role=textbox]').focus();yeeMuseKeyboard(422)")
 p.wait_for_timeout(120)
 assert p.evaluate("clip.style.translate===''")
 print('PASS composer gap, small gap, upper field, blur reset, modal exclusion and host scope')
