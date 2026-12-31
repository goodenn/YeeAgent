"""Run from project root after npm ci with Python Playwright + Chromium. No Tauri actions or network."""
from pathlib import Path
import subprocess,shutil,os,re
src=Path('src/main.ts').read_text()
def part(a,b):
 i=src.index(a)
 return src[i:src.index(b,i)]
js=src.rsplit('void bootstrap();',1)[0]+"""
window.__TAURI_INTERNALS__={invoke:async()=>null,convertFileSrc:()=>''};
window.grow=autoResizeComposerTextarea;
window.installKeyboard=()=>installIosViewport(()=>{});
window.testMuse=async()=>{
 preview('muse-chat','zh-CN','light');
 const a=snapshot.accounts[0], calls=[], saved=window.__TAURI_INTERNALS__.invoke;
 a.lightweightChat=false;
 const prefs=new Map();
 Object.defineProperty(window,'localStorage',{configurable:true,value:{getItem:k=>prefs.get(k)??null,setItem:(k,v)=>prefs.set(k,v),removeItem:k=>prefs.delete(k)}});
 window.__TAURI_INTERNALS__.invoke=async(cmd,args)=>{
   if(cmd==='set_account_lightweight_chat'){calls.push(args.enabled);a.lightweightChat=args.enabled}
   if(cmd==='switch_account')calls.push('enter');
   return snapshot;
 };
 const enter=()=>callCommand('switch_account',{providerId:'muse',uuid:a.uuid});
 await enter();
 if(!usesNativeDirectStage(a))throw Error('Muse did not open native chat');
 await enter();
 a.lightweightChat=false;rememberMuseMode(a.uuid,false);await enter();
 rememberMuseMode(a.uuid,true);a.authState='unauthenticated';await enter();
 window.__TAURI_INTERNALS__.invoke=saved;delete window.localStorage;
 return calls
};
window.clearTestDraft=()=>{delete cueDirectDrafts['dot:fixture']};
window.emptyDot=()=>{
 preview('dot','zh-CN','light');
 snapshot.cueDirectChats[0].messages=[];
 snapshot.promptTemplates=[{id:'tpl',shortcut:'hi',title:'问好',content:'Hello'}];
 snapshot.notes=[{id:'note',title:'test',content:'World',tags:[],updatedAtMs:1}];
 render();
};
window.currentSheet=()=>modal.kind;
window.busy=v=>modal.testing=v;
window.start=()=>{installMobileSheets(()=>modal,requestSheetClose);render()};
window.preview=(page,lang,theme)=>{
 setLanguage(lang);document.documentElement.dataset.theme=theme;
 const provider={id:'muse',enabled:true,name:'Muse · Meta',shortName:'Muse',entryUrl:'https://muse.ai/',verifiedMethods:[]};
 const account={providerId:'muse',uuid:'fixture',alias:'demo.account.with.a.very.long.address@fixture.invalid',authState:'authenticated',autoAlias:true};
 const state=snapshot={platform:'ios',providers:[provider],accounts:[account],settings:{globalShortcut:'',browserBridge:{},computerUse:{},localMcp:{},localGateway:{},broadcastPrompt:'你好',notificationSounds:{},displayScale:1},conflicts:[],groupChats:[],groups:[],activeProviderId:'muse',proxyPools:[],externalAgents:[],notes:[],cloudAccount:{},chatGroups:[],accountGroups:[],promptTemplates:[],announcements:[],providerOrder:['muse']};
 if(page.startsWith('dot')||page==='room'){
   provider.id=account.providerId=state.activeProviderId='dot';provider.name=provider.shortName='Dot';
   account.quotaText='Plus · ChatGPT Dot 原生通道';
   state.cueDirectChats=[{providerId:'dot',accountUuid:'fixture',messages:[
    {role:'user',content:lang==='en'?'Can you help me plan today?':'今天的计划怎么安排？',createdAtMs:1800000000000,id:'1',status:'done'},
    {role:'assistant',content:lang==='en'?'Start with the most important task.':'先选一件今天最重要的事，给它留一段不被打扰的时间。',createdAtMs:1800000001000,id:'2',status:'done'}
   ]}];
   state.directChats=[];state.providerOrder=['dot'];account.email=account.alias;
   if(page==='room'){
     state.activeGroupId='demo';
     state.groupChats=[{id:'demo',name:'AI 群聊 Demo',members:[],messages:[]}];
     modal={kind:'none'};
     document.querySelector('#app').innerHTML='<div class="mobile-shell wx-mobile">'+renderGroupRightStage(state)+'</div>';
     autoResizeComposerTextarea(document.querySelector('#group-chat-input'));return;
   }
 }
 const initialTab=page;
 """+part('const bridgeCfg = state.settings.browserBridge;\n    const cu = state.settings.computerUse;', 'await setModal(openingModal);')+"""
 const [kind,sub]=page.split(':');
 if(kind!=='start')mobileTab=['contacts','me','messages'].includes(kind)?kind:'me';
 const unreadTotal=0,anyGroupNeedsAuth=false,hasAppUpdate=false,root=document.querySelector('#app');
 modal=mobileTab===kind||kind==='start'?{kind:'none'}:['general','appearance','automation','broadcast','notifications','network'].includes(kind)?openingModal:
 {kind,account,providerFilter:'all',statusFilter:'all',rolesDraft:{},adaptersJsonDraft:'',skillContentDraft:'',skillNameDraft:'',skillDescDraft:'',tplNameDraft:'',tplDescDraft:'',serverUrl:'',confirmPassword:'',inviteCode:'',devices:[],resetEmail:'',resetCode:'',resetNewPassword:'',resetConfirmPassword:'',tab:sub||'file',fileExportPassDraft:'',fileImportPassDraft:'',lanPullAddrDraft:'',lanPullPassDraft:'',lanSharePassDraft:'',relayUrlDraft:'',selfHostedInviteDraft:'',selfHostedPassDraft:'',webdavFilenameDraft:'',webdavPassDraft:'',webdavUrlDraft:'',webdavUserDraft:'',cloudConfigImportDraft:'',selectedMembers:[],skillsDraft:[],tplStepsDraft:[],localBrainKeysDraft:[],fetchedModels:[],orderDraft:[],hiddenDraft:[],shortNameDraft:'',entryUrlDraft:'',allowedHostsDraft:'',shortcutDraft:'',tagsDraft:'',peerUuids:[],inviteUrl:'',search:'',selectedAccountKeys:[],selfHostedDevices:[],username:'',password:'',name:'Preview.png',url:'',apiKeyDraft:'',commandDraft:'',argsDraft:'',workdirDraft:'',baseUrlDraft:'',avatarUrlDraft:'',modelDraft:'',contextDraft:'',contentDraft:'',targetGroupDraft:'',renameDraft:'',sourceLabelDraft:'',fileImportJsonDraft:'',webdavSyncPassDraft:'',providerId:'muse',draft:'',proxyDraft:'',nameDraft:kind==="group"?"Demo":"默认代理池",sourceTab:sub||'sub',selectedAccounts:[],accountNodeDraft:{},subNodes:[],proxiesDraft:'',subFilterDraft:'',subUrlDraft:'',timezoneDraft:'',testTargetProviderId:'generic',members:[],selected:[],query:'',notes:[],items:[],files:[],templates:[],agents:[],titleDraft:'',bodyDraft:'',filter:'',authTab:'login',selectedKeys:[],accountKeys:[],groupNameDraft:'',entries:[],group:{members:[],id:'1',name:'Demo'}};
 if(page==='muse-chat'){
   account.lightweightChat=true;
   modal={kind:'cue-auth',providerId:'muse',uuid:'fixture'};
 }
 if(page.startsWith('dot')){
   if(page==='dotlogin')account.authState='unauthenticated';
   modal={kind:'cue-auth',providerId:'dot',uuid:'fixture'};
 }
 """+part('const mobileBodyHtml =','\n    }\n  } else {\n    syncDesktopNoticeAutoDismiss')+"""
 autoResizeComposerTextarea(document.querySelector('#cue-direct-input'));
 document.querySelector('.settings-tab-btn.active')?.scrollIntoView({inline:'center',block:'nearest'});
}
"""
code=subprocess.run(['node_modules/.bin/esbuild','--bundle','--loader:.css=empty','--loader=ts','--resolve-extensions=.ts,.js,.json','--platform=browser','--define:import.meta.env.DEV=false','--log-level=error'],cwd='.',input=js.replace('from "./','from "./src/').replace("from './","from './src/").replace('import("./','import("./src/').replace('import "./','import "./src/'),text=True,capture_output=True)
if code.returncode:raise Exception(code.stderr[:600])
pages='dot muse-chat dotlogin room contacts messages me general appearance automation broadcast notifications network proxy-pool proxy-pool:manual add rename dashboard group group-files group-knowledge:context group-knowledge:skills group-knowledge:roles group-knowledge:adapters brain chat-filter-config external-agents custom-provider prompt-templates notes-mobile note-editor note-picker muse-network account-groups command-palette sync sync:lan sync:webdav account confirmRelogin delete-group media-preview'.split()
out=Path(os.getenv('OUT','/tmp/shots'));out.mkdir(exist_ok=True)
def gestures(p):
 p.set_default_timeout(3000)
 p.set_viewport_size({'width':430,'height':932})
 p.evaluate("preview('start','zh-CN','light');start()")
 def check(kind):
  p.wait_for_function("k=>currentSheet()===k",arg=kind)
 def drag(selector,x,y):
  p.locator(selector).first.evaluate("""(el,[dx,dy])=>{
   const r=el.getBoundingClientRect();
   function emit(type,x,y){
    const touch=new Touch({identifier:1,target:el,clientX:r.left+30+x,clientY:r.top+10+y});
    el.dispatchEvent(new TouchEvent(type,{bubbles:true,cancelable:true,changedTouches:[touch],touches:type==='touchend'?[]:[touch]}))
   }
   emit('touchstart',0,0); emit('touchmove',dx,dy); emit('touchend',dx,dy);
  }""",[x,y])
 assert p.locator('[data-mobile-tab]').evaluate_all("els=>els.map(e=>e.dataset.mobileTab)")==['messages','contacts','me']
 assert p.locator('.mobile-nav-item.active').get_attribute('data-mobile-tab')=='messages'
 drag('.mobile-im-body',-90,0)
 assert p.locator('.mobile-nav-item.active').get_attribute('data-mobile-tab')=='contacts'
 p.click('[data-mobile-tab="me"]')
 p.eval_on_selector('.mobile-im-scroll','e=>e.scrollTop=175')
 old=p.eval_on_selector('.mobile-im-scroll','e=>e.scrollTop')
 assert old>0
 p.click('[data-mobile-tab="messages"]')
 p.click('[data-mobile-tab="me"]')
 assert p.eval_on_selector('.mobile-im-scroll','e=>e.scrollTop')==old
 p.click('[data-mobile-tab="me"]')
 p.wait_for_function("document.querySelector('.mobile-im-scroll').scrollTop===0")
 p.click('#settings-btn')
 check('settings')
 p.click('[data-settings-tab="network"]')
 p.click('#settings-open-proxy-pool-btn')
 check('proxy-pool')
 p.evaluate('busy(true)')
 p.touchscreen.tap(10,12)
 check('proxy-pool')
 p.evaluate('busy(false)')
 p.tap('#pool-name-input')
 p.evaluate("document.documentElement.classList.add('ios-kb-open')")
 p.touchscreen.tap(10,12)
 check('proxy-pool')
 p.evaluate("document.documentElement.classList.remove('ios-kb-open')")
 check('proxy-pool')
 p.touchscreen.tap(10,12)
 check('settings')
 assert p.locator('.settings-tab-btn.active').get_attribute('data-settings-tab')=='network'
 drag('.modal-card',0,22)
 check('settings')
 # A real touch sequence also exercises the browser's scrolling arbitration.
 cdp=p.context.new_cdp_session(p)
 box=p.locator('.modal-card').first.bounding_box()
 for dy in [0,14,32,56,80,105]:
  cdp.send('Input.dispatchTouchEvent',{'type':'touchMove' if dy else 'touchStart','touchPoints':[{'x':215,'y':box['y']+10+dy}]})
 cdp.send('Input.dispatchTouchEvent',{'type':'touchEnd','touchPoints':[]})
 cdp.detach()
 check('none')
 p.click('#open-notes-mobile-btn')
 p.click('#notes-new-btn')
 check('note-editor')
 p.locator('.note-editor-card input').first.fill('keep me')
 p.touchscreen.tap(10,12)
 p.click('.yee-discard [value=keep]')
 check('note-editor')
 assert p.locator('.note-editor-card input').first.input_value()=='keep me'

 p.click('#modal-cancel-btn')
 if os.getenv('PROMPT_TEST'): p.screenshot(path=out/'confirm.png')
 p.click('.yee-discard [value=discard]')
 check('notes-mobile')
 p.touchscreen.tap(10,12)
 check('none')
 print("PASS navigation, swipe order, scroll retention, re-tap, nested sheets, busy, backdrop, pull threshold and draft protection")

def chats(p):
 p.evaluate("""()=>{
 const v=new EventTarget();v.scale=1;v.offsetTop=0;v.height=innerHeight;
 Object.defineProperty(window,'visualViewport',{value:v,configurable:true});
 window.keyboard=(height,pan,native)=>{
   v.height=height;v.offsetTop=pan;v.dispatchEvent(new Event('resize'));
   window.dispatchEvent(new CustomEvent('yee-keyboard',{detail:native/innerWidth}));
 };
 window.installKeyboard();
 }""")
 count=0
 for w,h,k in [(430,932,527),(320,568,248),(375,812,410),(393,852,445),(820,1180,744),(932,430,174)]:
  p.set_viewport_size(dict(width=w,height=h))
  for lang,theme in [('zh-CN','light'),('en','dark')]:
   for name in ['dot','room','muse-chat']:
    p.evaluate('a=>preview(...a)',[name,lang,theme])
    for visual,pan,native,lines in [(h,0,k,1),(k+44,0,k,1),(k,77,0,4),(k,0,k,6),(h,0,0,0)]:
     r=p.evaluate("""async ([vh,pan,n,l])=>{
       const e=document.querySelector('.group-input-row textarea');
       if(!e)throw Error('missing composer');
       const header=document.querySelector('.dot-header');
       if(header && !l && (header.offsetHeight>125||header.querySelector('.wx-mob-hdr-ops').scrollWidth>header.querySelector('.wx-mob-hdr-ops').clientWidth+1))return ['header',header.offsetHeight];
       if(innerWidth===430 && e.clientWidth<225)return ['width',e.clientWidth];
       if(l)e.focus({preventScroll:true});else e.blur();
       e.value=l>1?'Line\\n'.repeat(l):'';window.grow(e);keyboard(vh,pan,n);
       await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));
       const g=e.closest('.group-input-row'),c=document.createElement('canvas').getContext('2d'),style=getComputedStyle(e);
       c.font=style.fontSize+' '+style.fontFamily;
       const text=c.measureText(e.placeholder).width+parseFloat(style.paddingLeft)+parseFloat(style.paddingRight);
       const rect=g.getBoundingClientRect(),bottom=Math.min(vh,n||vh)+pan;
       if(rect.bottom>bottom-4||rect.top<pan||text>e.clientWidth+1||e.clientHeight<34||g.scrollWidth>g.clientWidth+1)
        return [rect.top,rect.bottom,bottom,text,e.clientWidth,e.clientHeight,g.scrollWidth,g.clientWidth];
       return null
      }""",[visual,pan,native,lines])
     if r: failures.append((w,lang,name,visual,pan,lines,r))
     if w==430 and visual==k+44 and not os.getenv('FAST'):
      p.screenshot(path=out/f'{w}-{lang}-{name}-keyboard.png',clip=dict(x=0,y=0,width=w,height=k))
     count+=1
    if name in ('dot','muse-chat'):
     assert p.locator('.mobile-id-line .wx-hdr-presence').count()==1
     assert p.locator('.cue-direct-sub .proto').count()==1
     if name=='dot':
      assert p.locator('.mobile-plan').inner_text()=='Plus'
      if w>=430:
       assert p.locator('.mobile-channel').evaluate('e=>e.scrollWidth<=e.clientWidth+1')
     else: assert p.locator('#direct-switch-webview-btn').is_visible()
 print('Keyboard checks:',count)
 p.set_viewport_size(dict(width=430,height=932))
 total=0
 for name in pages:
  p.evaluate('a=>preview(a,"zh-CN","light")',name)
  result=p.evaluate("""async ()=>{
    const scope=document.querySelector('.inline-modal')||document.querySelector('.wx-mobile');
    scope.querySelectorAll("details").forEach(el=>el.open=true);
    const fields=[...scope.querySelectorAll('textarea,input:not([type=checkbox],[type=radio],[type=file],[type=range],[type=hidden],[type=color])')].filter(x=>x.offsetWidth&&!x.disabled&&!x.readOnly);
    const errors=[];
    for(const field of fields){
      field.focus({preventScroll:true});if(document.activeElement!==field)errors.push([field.id,"focus failed"]);keyboard(571,0,527);
      await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));
      const b=field.getBoundingClientRect();
      if(b.top<55||b.bottom>528||b.height<24)errors.push([field.id,b.top,b.bottom]);
      field.blur();keyboard(932,0,0);
      await new Promise(r=>requestAnimationFrame(r));
    }
    return [fields.length,errors];
  }""")
  total+=result[0]
  if result[1]: failures.append((name,result[1]))
 print('Focused fields:',total)


if os.getenv('WK_EXPORT'):
 import json
 bundle=Path(os.environ['WK_EXPORT'])
 (bundle/'app.js').write_text(re.sub(r'import_meta[0-9]*[.]glob', '(() => ({}))',code.stdout)+'\nwindow.pages='+json.dumps(pages))
 (bundle/'index.html').write_text("""<!doctype html><html lang="zh-CN" data-platform="ios"><head><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover,maximum-scale=1"><link rel="stylesheet" href="styles.css"><style>*{transition:none!important;animation:none!important}</style></head><body><div id="app"></div><script src="app.js"></script></body></html>""")
 shutil.copy('src/styles.css',bundle)
 raise SystemExit
from playwright.sync_api import sync_playwright
with sync_playwright() as pw:
 browser=pw.chromium.launch(executable_path=shutil.which('chromium'),args=['--disable-gpu'])
 p=browser.new_page(has_touch=True)
 p.route("**/*",lambda r:r.fulfill(path="public/logos/"+r.request.url.split("/")[-1]) if r.request.url in ("https://fixture.invalid/logos/muse.png","https://fixture.invalid/logos/dot.png") else r.abort())
 p.on('pageerror',lambda e:print(str(e)[:90]))
 p.set_content('<!doctype html><html lang="zh-CN" data-platform="ios"><head><base href="https://fixture.invalid/"></head><body><div id="app"></div></body></html>')
 p.add_style_tag(content=re.sub(r'env\(safe-area-inset-(top|bottom|left|right)[^)]*\)',r'var(--safe-\1,0px)',Path('src/styles.css').read_text())+':root{--safe-top:59px;--safe-bottom:34px}@media(orientation:landscape) and (max-height:500px){:root{--safe-top:0px;--safe-bottom:21px;--safe-left:59px;--safe-right:59px}}'+'*{transition:none!important;animation:none!important}')
 failures=[]; count=0
 p.add_script_tag(content=re.sub(r'import_meta[0-9]*[.]glob', '(() => ({}))',code.stdout))
 gestures(p)
 p.evaluate('emptyDot()')
 p.fill('#cue-direct-input','Draft')
 for btn,picker,expected in [('template','[data-insert-tpl-id]','Draft\nHello'),('note','[data-pick-note-id]','Draft\nHello\n\n[笔记: test]\nWorld')]:
  p.tap('#direct-'+btn+'-btn')
  p.tap(picker)
  assert p.input_value('#cue-direct-input')==expected,p.input_value('#cue-direct-input')
  p.tap('#direct-'+btn+'-btn')
  p.tap('#modal-cancel-btn')
  assert p.input_value('#cue-direct-input')==expected
 p.evaluate('clearTestDraft()')
 assert p.evaluate('testMuse()')==[True,'enter','enter','enter','enter']
 print('PASS Muse first entry, reentry, explicit web default and login')
 print('PASS empty Dot draft, prompt, note and return')
 for w,h in [(430,932),(320,568),(375,812),(393,852),(820,1180),(932,430)][:int(os.getenv('N',6))]:
  p.set_viewport_size({'width':w,'height':h})
  for lang,theme in [('zh-CN','light'),('en','dark')][:int(os.getenv('L',2))]:
   for name in pages:
    p.evaluate('a=>preview(...a)',[name,lang,theme])
    count+=1
    if name in ('dot','muse-chat'):
     assert p.locator('.mobile-id-line .wx-hdr-presence').count()==1
     assert p.locator('.cue-direct-sub .proto').count()==1
     if name=='dot':
      assert p.locator('.mobile-plan').inner_text()=='Plus'
      if w>=430:
       assert p.locator('.mobile-channel').evaluate('e=>e.scrollWidth<=e.clientWidth+1')
     else: assert p.locator('#direct-switch-webview-btn').is_visible()
    r=p.evaluate("""()=>{const a=document.querySelector('.inline-modal')||document.querySelector('.wx-mobile');
     const arr=[];for(const el of a.querySelectorAll('select,input,textarea,button,.setting-row,.modal-card,.appearance-section,.modal-footer,.pool-source-tabs,.sync-inline-row,.modal-desc,.modal-title,.settings-tab-body,.pool-source-header,.notify-sound-controls')){
      if(!el.offsetWidth||el.closest('.settings-tabs,.pool-tabs,.mobile-tabs'))continue;
      const b=el.getBoundingClientRect(),u=el.parentElement.getBoundingClientRect();
      if(b.right>innerWidth+1||b.left<-1||b.right>u.right+1||b.left<u.left-1||el.matches('button,.modal-title,.settings-tab-body,.modal-card,.pool-source-header,.notify-sound-controls')&&el.scrollWidth>el.clientWidth+2)arr.push([el.id||el.className,Math.round(b.left),Math.round(b.right),Math.round(u.right)]);
     }
     return [arr.slice(0,4),[...a.querySelectorAll('#modal-broadcast-channel,#pool-test-target-select,#pool-test-btn,#pool-sub-fetch-btn,#pool-sub-url-input')].map(el=>[el.id,el.offsetHeight])]}""")
    expected={'broadcast':1,'proxy-pool':4,'proxy-pool:manual':2}
    if r[0] or len(r[1])!=expected.get(name,0) or any(height!=36 for _,height in r[1]):
     failures.append((w,lang,name,r))

    if not os.getenv('FAST') and (w==430 or os.getenv('ALL')):p.screenshot(path=out/f'{w}-{lang}-{name.replace(":", "-")}.png')
 chats(p)
 browser.close()

assert not failures,failures
print('PASS',count,'rendered layouts across',len(pages),'views')
