"""Run from project root after npm ci. Requires Python Playwright and Chromium.
Synthetic visualViewport dimensions, real compiled viewport handler and account template."""
from pathlib import Path
from playwright.sync_api import sync_playwright
import shutil,subprocess
src=Path('src/main.ts').read_text()
start=src.index('  if (modal.kind === "add" || modal.kind === "rename") {',src.index('function renderModal('))
end=src.index('  if (modal.kind === "group") {',start)
def compile_ts(s):
 return subprocess.check_output(['node','-e',"""const ts=require('typescript');process.stdout.write(ts.transpile(require('fs').readFileSync(0,'utf8'),{target:ts.ScriptTarget.ES2022,module:ts.ModuleKind.ESNext}))"""],input=s,text=True)
render=compile_ts("""function account(kind){
 const platform='ios',provider={id:'muse'},modal={kind,providerId:'muse',account:{providerId:'muse'},draft:'',proxyDraft:''},state={providers:[provider],accounts:[],platform,settings:{}};
 const t=(s,x)=>s.replace('{0}',x),tHtml=t,escapeHtml=x=>x||'',localizeProviderShortName=()=>'Muse',supportsAccountProxy=()=>true,hasProExtensions=()=>false,formatCookieExpiry=()=>null,modalOverlayClass=()=>'inline-modal',collectAllAccountGroupNames=()=>[],renderInlineProxySponsorStrip=()=>'',renderInlineProxySponsorTabs=()=>'',isMobilePlatform=()=>true,pluginsBridge=null,TIMEZONE_PRESETS=['跟随系统','纽约','洛杉矶','伦敦','东京','新加坡','上海','UTC'].map(label=>({label,value:label}));
"""+src[start:end]+'}')
code=compile_ts(Path('src/iosViewport.ts').read_text().replace('export function','function'))
with sync_playwright() as p:
 b=p.chromium.launch(executable_path=shutil.which('chromium'),args=['--disable-gpu'])
 page=b.new_page()
 page.route('**/*',lambda r:r.abort())
 page.set_content('<html lang="zh-CN" data-platform="ios"><body><div id="app"><div class="mobile-shell mobile-im-shell wx-mobile"></div></div></body></html>')
 page.add_style_tag(content=Path('src/styles.css').read_text().replace('env(safe-area-inset-top,0px)','var(--test-safe,0px)'))
 page.add_script_tag(content=render+code+"""
 const vv=new EventTarget();
 Object.defineProperty(window,'visualViewport',{value:vv});
 vv.scale=1;
 function resize(h,t=0){vv.height=h;vv.offsetTop=t;vv.dispatchEvent(new Event('resize'))}
 resize(innerHeight);
 installIosViewport(()=>{});
 function mount(html){document.querySelector('.wx-mobile').innerHTML=html}
 """)
 def check(field,h,t=0):
  r=page.evaluate("""async ([id,h,t])=>{
    const el=document.querySelector(id);el.focus({preventScroll:true});resize(h,t);
    await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));
    const bounds=x=>{const a=x.getBoundingClientRect();return [a.top,a.bottom]};
    let [top,bot]=bounds(el);
    for(let box=el.parentElement;box&&!box.matches('.wx-mobile');box=box.parentElement){
      if(['auto','hidden','scroll'].includes(getComputedStyle(box).overflowY)){
        const [a,b]=bounds(box);
        if(top<a-2||bot>b+2)return ['clipped',id,top,bot,box.className,a,b];
      }
    }
    if(top<t-1||bot>h+t+1)return ['covered',id,top,bot,h+t];
    const btn=document.querySelector('#modal-confirm-btn');
    if(btn&&h>=360&&bounds(btn)[1]>h+t+1)return ['footer',bounds(btn)];
    return true;
  }""",[field,h,t])
  assert r==True,(width,h,r)
 for width,height,h in [(430,932,527),(375,812,410),(320,568,248),(932,430,174),(820,1180,744)]:
  page.set_viewport_size({'width':width,'height':height})
  page.evaluate("w=>document.documentElement.style.setProperty('--test-safe',w===430?'59px':'0px')",width)
  for kind in ['add','rename']:
   page.evaluate('kind=>mount(account(kind))',kind)
   for field in ['#modal-alias-input','#modal-group-input','#modal-proxy-input','#modal-timezone-input','#modal-cookie-import-input','#modal-alias-input']:
    check(field,h)
   check('#modal-timezone-input',h-28,18)
   page.evaluate('()=>{document.activeElement.blur();resize(innerHeight)}')
   page.wait_for_timeout(60)
   assert page.evaluate("!document.documentElement.classList.contains('ios-kb-open')")
  for card,body in [('settings-modal-card','settings-tab-body'),('group-modal-card','group-knowledge-body')]:
   page.evaluate("""([c,b])=>mount('<div class="inline-modal"><div class="modal-card '+c+'"><div class="modal-title">Edit</div><div class="'+b+'"><input class="modal-input"><div style="height:760px;flex:none"></div><textarea id="last" rows="2"></textarea></div><div class="modal-footer"><button>OK</button></div></div></div>')""",[card,body])
   check('#last',h)
  page.evaluate("""()=>mount('<div class="mobile-im-body"><input id="search"></div>')""")
  check('#search',h)
  page.evaluate("""()=>mount('<div class="inline-modal direct-fullscreen-overlay"><div class="modal-card cue-direct-modal"><div style="flex:1"></div><div class="group-composer"><textarea id="chat"></textarea></div></div></div>')""")
  check('#chat',h,15)
  print('PASS',width,height,h)
 b.close()
