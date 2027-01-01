// Run with Node >=22.13. Executes the injected script against synthetic
// viewport geometry. No native WebKit, third-party page, network or account.
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
import { stripTypeScriptTypes } from "node:module";

const swift = fs.readFileSync("src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift", "utf8");
const script = swift.split('let museKeyboardScript = #"""')[1].split('"""#')[0];

function fixture({width=430, height=422, gap=100, zoom=1, pan=0, lines=1, type="div", host="muse.ai",
                  combined=false, clip=false, split=false, inline=false, noFocus=false, opaque=false}={}) {
  const u=1/zoom, W=width*u, H=height*u;
  let raf=0, callback=null, nextTimer=0, now=0;
  const events={}, timers=new Map(), cancelledRafs=[];
  const vv={width:W,height:H,offsetLeft:0,offsetTop:pan,scale:zoom,addEventListener(k,f){events[k]=f}};
  const doc={};
  class Node {
    constructor(tag,x,y,w,h,parent=null) {
      this.tag=tag; this.x=x; this.y=y; this.w=w; this.h=h;
      this.isConnected=true; this.children=[]; this.parentElement=parent;
      parent?.children.push(this);
      const props=new Map();
      this.style={
        setProperty:(k,v)=>props.set(k,v), removeProperty:k=>props.delete(k),
        getPropertyValue:k=>props.get(k)??"",getPropertyPriority:()=>"",
      };
    }
    prop(k) {return this.style.getPropertyValue(k)}
    matches(sel) {
      if (sel.startsWith("dialog")) return ["dialog","search","password"].includes(this.tag);
      return sel.startsWith("textarea") && ["textbox","textarea","input"].includes(this.tag);
    }
    closest(sel){return this.matches(sel)?this:this.parentElement?.closest(sel)}
    contains(n){return n===this || this.children.some(k=>k.contains(n))}
    querySelectorAll(sel){return this.children.flatMap(k=>[...(k.matches(sel)?[k]:[]),...k.querySelectorAll(sel)])}
    querySelector(sel){return this.querySelectorAll(sel)[0]}
    getRootNode(){return doc}
    offset() {
      const own=Number.parseFloat(this.prop("translate").split(" ")[1])||
        Number.parseFloat(this.prop("transform").match(/translateY\(([-.\d]+)/)?.[1])||0;
      return own+(this.parentElement?.offset()||0);
    }
    getBoundingClientRect(){
      const top=this.y+this.offset();
      return {left:this.x,top,width:this.w,height:this.h,bottom:top+this.h,right:this.x+this.w};
    }
  }
  const root=doc.documentElement=new Node("html",0,0,W,H);
  const body=doc.body=new Node("body",0,0,W,H,root);
  const end=pan+H-gap*u;
  const h=(58+(lines-1)*21)*u;
  const footer=combined||clip?new Node("footer",0,end-h,W,h+(combined?gap*u:0),body):body;
  const row=split ? null : new Node("pill",12*u,end-h,W-24*u,h,footer);
  const peers=split ? [new Node("plus",12*u,end-h,50*u,h,body),
                       new Node("mic",W-62*u,end-h,50*u,h,body)] : [];
  const tabs=new Node("nav",0,end+14*u,W,Math.max(0,gap-14)*u,combined?footer:body);
  const field=new Node(type==="div"?"textbox":type,65*u,end-h+16*u,W-130*u,h-32*u,row || body);
  if (inline) row.style.setProperty("translate","3px 0px");
  doc.activeElement=noFocus?body:field;
  doc.querySelectorAll=sel=>root.querySelectorAll(sel);
  doc.addEventListener=(k,f)=>events[k]=f;
  doc.elementsFromPoint=(x,y)=>[field,...peers,row,tabs,footer,body,root].filter(Boolean).filter(el=>{
    const r=el.getBoundingClientRect();
    return el.prop("visibility")!=="hidden"&&x>=r.left&&x<=r.right&&y>=r.top&&y<=r.bottom;
  });
  doc.elementFromPoint=(x,y)=>doc.elementsFromPoint(x,y)[0];
  const win={visualViewport:vv,addEventListener:(k,f)=>events[k]=f};
  const env={window:win,document:doc,location:new URL("https://"+host+"/"),innerHeight:H,
    ResizeObserver:class{disconnect(){} observe(){}},MutationObserver:class{observe(){}},
    clearTimeout(id){timers.delete(id)},
    setTimeout(cb,ms){const id=++nextTimer;timers.set(id,{at:now+Math.max(0,ms),cb});return id},
    requestAnimationFrame(cb){callback=cb;return ++raf},
    cancelAnimationFrame(id){cancelledRafs.push(id);callback=null},
    getComputedStyle:el=>({translate:el.prop("translate")||"none",transform:el.prop("transform")||"none",
      position:"relative",clipPath:"none",contain:"none",overflowY:clip&&el===footer?"hidden":"visible"}),
    CSS:{supports:()=>!opaque}};
  vm.runInNewContext(script,env);
  function tick(h) {
    if(h!==undefined)win.yeeMuseKeyboard(h,width);
    const fn=callback;callback=null;fn?.();
  }
  function advance(ms) {
    const target=now+ms;
    while (true) {
      let nextId=null, nextAt=Infinity;
      for (const [id,entry] of timers) if (entry.at<=target && entry.at<nextAt) { nextAt=entry.at; nextId=id; }
      if (nextId===null) break;
      now=nextAt;
      const entry=timers.get(nextId); timers.delete(nextId); entry.cb();
    }
    now=target;
  }
  return {win,doc,row,tabs,field,peers,events,footer,tick,advance,timers,cancelledRafs,
    hasRaf:()=>callback!==null,env,delta:()=>Math.round((pan+H-row.getBoundingClientRect().bottom)/u)};
}

for (const lines of [1,2,3]) {
  const cells=fixture({split:true,lines});
  cells.tick(422);
  assert.equal(cells.field.offset(),93);
  assert.ok(cells.peers.every(el=>el.offset()===93));
  assert.equal(cells.tabs.prop("visibility"),"hidden");
  cells.events.compositionstart();
  cells.events.input({isComposing:true});cells.tick();
  assert.ok(cells.peers.every(el=>el.offset()===cells.field.offset()));
  cells.events.compositionend();cells.tick();
  cells.tick(0);
  assert.ok([cells.field,...cells.peers].every(el=>el.offset()===0));
  assert.equal(cells.tabs.prop("visibility"),"");
}
const layouts=[
  {},{type:"textarea",width:375,height:338},{width:390,zoom:1.15,pan:38,gap:95,lines:2},
  {type:"input",width:320,height:253,lines:3,gap:85},{combined:true},{clip:true},
  {clip:true,combined:true},{inline:true},{opaque:true},{noFocus:true},{gap:-115},{gap:7},
  {width:393,lines:4,pan:32,height:390,gap:82}
];
for(const opt of layouts) {
  const a=fixture(opt);
  const before=a.delta();
  const h=opt.height||422;
  a.tick(h);
  assert.equal(a.delta(),7,JSON.stringify(opt));
  if(before>45 && !opt.combined)assert.equal(a.tabs.prop("visibility"),"hidden");
  a.events.input({isComposing:false});a.tick();
  assert.equal(a.delta(),7,"no cumulative offset");
  a.doc.activeElement=a.doc.body;a.events.focusout();a.tick();
  assert.equal(a.delta(),7,"await keyboard dismissal");
  a.tick(h-32);
  assert.equal(a.delta(),39,"keyboard candidate strip changed");
  a.tick(0);
  assert.equal(a.delta(),before,"original layout restored");
  assert.equal(a.tabs.prop("visibility"),"");
  assert.equal(a.row.prop("translate"),opt.inline?"3px 0px":"");
  a.events.pagehide();
}
for (const opt of [{type:"search"},{type:"password"},{gap:260},{width:800},{zoom:2}]) {
  const a=fixture(opt);const before=a.delta();a.tick(422);assert.equal(a.delta(),before);
}
const modal=fixture();modal.row.tag="dialog";modal.tick(422);assert.equal(modal.delta(),100);
assert.equal(fixture({host:"muse.ai.invalid"}).win.yeeMuseKeyboard,undefined);
console.log("PASS 14 simulated keyboard layouts, recovery and 7 exclusion cases");
{
  // 1) Normal frame runs immediately via tick and settles single 310ms calibration.
  const normal=fixture();
  normal.tick(422);
  assert.equal(normal.delta(),7);
  assert.equal(normal.tabs.prop("visibility"),"hidden");
  assert.equal(normal.hasRaf(),false);
  assert.equal(normal.timers.size,1);
  normal.advance(310);
  assert.equal(normal.delta(),7);
  assert.equal(normal.timers.size,0);
  // 2) Paused rAF (non-zero handle) falls back at 310ms, cancels stale rAF, and restores on close.
  const paused=fixture();
  paused.win.yeeMuseKeyboard(422,430);
  assert.equal(paused.hasRaf(),true);
  assert.equal(paused.timers.size,1);
  paused.advance(250);
  assert.equal(paused.delta(),100);
  paused.advance(60);
  assert.equal(paused.delta(),7);
  assert.equal(paused.tabs.prop("visibility"),"hidden");
  assert.equal(paused.hasRaf(),false);
  assert.ok(paused.cancelledRafs.length>=1);
  paused.win.yeeMuseKeyboard(0,430);
  paused.advance(310);
  assert.equal(paused.delta(),100);
  assert.equal(paused.tabs.prop("visibility"),"");
  // 3) Continuous updates during paused rAF keep single timer without starvation.
  const burst=fixture();
  burst.advance(310);
  burst.win.yeeMuseKeyboard(422,430);
  burst.advance(100);
  burst.events.input({isComposing:false});
  assert.equal(burst.timers.size,1);
  burst.advance(100);
  burst.win.yeeMuseKeyboard(422,430);
  assert.equal(burst.timers.size,1);
  assert.equal(burst.delta(),100);
  burst.advance(110);
  assert.equal(burst.delta(),7);
  assert.equal(burst.tabs.prop("visibility"),"hidden");
  assert.equal(burst.hasRaf(),false);
  assert.equal(burst.timers.size,0);
  // 4) pagehide cancels pending rAF + timer, restores layout, and suppresses late sync.
  const hide=fixture();
  hide.win.yeeMuseKeyboard(422,430);
  hide.advance(310);
  assert.equal(hide.delta(),7);
  hide.win.yeeMuseKeyboard(422,430);
  assert.equal(hide.hasRaf(),true);
  assert.equal(hide.timers.size,1);
  hide.events.pagehide();
  assert.equal(hide.hasRaf(),false);
  assert.equal(hide.timers.size,0);
  assert.equal(hide.delta(),100);
  assert.equal(hide.tabs.prop("visibility"),"");
  hide.advance(1000);
  assert.equal(hide.delta(),100);
  assert.equal(hide.tabs.prop("visibility"),"");
}
console.log("PASS 4 museKeyboardScript scheduler cases (normal, paused rAF, burst, pagehide)");

// Exercise the real gesture state machine with a controllable animation clock.
const viewport=fs.readFileSync("src/iosViewport.ts","utf8");
const back=stripTypeScriptTypes(viewport.slice(viewport.indexOf("function installEdgeBack()")));
for(const test of ["left","right","cancel","hide","replace","bounce","reduced","rotate","pagehide"]) {
  let closed=0, current, animations=[],events={};
  class Element {
    closest(){return null}
    animate(frames) {
      const anim={frames,active:true,pause(){},cancel(){this.active=false}};
      animations.push(anim);return anim;
    }
  }
  current=new Element();
  const register=(k,f)=>events[k]=f;
  const window={innerWidth:430,addEventListener:register,getSelection(){},__maamHandleAndroidBack(){
    assert.ok(animations.every(a=>!a.active),"stale transform at list render");closed++;
  }};
  const document={documentElement:{dataset:{reduceMotion:String(test==="reduced")}},
    addEventListener:register,querySelector:q=>q.includes("inline-modal")?current:null};
  vm.runInNewContext(back+"\ninstallEdgeBack()",{window,document,Element,performance:{now:()=>150}});
  const point=x=>({identifier:2,clientX:test==="right"?430-x:x,clientY:130});
  events.touchstart({target:current,touches:[point(4)]});
  for(let x=18;x<=102;x+=2) events.touchmove({touches:[point(x)]});
  assert.ok(animations.length<=1);
  if(test==="cancel")events.touchcancel();
  events.touchend({changedTouches:[point(test==="bounce"?40:102)],touches:[],stopPropagation(){}});
  if(test==="replace")current=new Element();
  if(test==="hide")events.visibilitychange();
  if(test==="rotate")events.orientationchange();
  if(test==="pagehide")events.pagehide();
  for(const a of animations)a.onfinish?.();
  assert.equal(closed,["left","right","reduced"].includes(test)?1:0,test);
  assert.ok(animations.every(a=>!a.active),test);
}
console.log("PASS 9 gesture compositor, cancellation and stale-page cases");

// Evaluate the shipped account template using long aliases and both UI modes.
const ts=fs.readFileSync("src/main.ts","utf8");
const part=(start,end)=>{
  const a=ts.indexOf(start), b=ts.indexOf(end,a);
  assert.ok(a>=0 && b>a);return ts.slice(a,b);
};
const rowSource=part("    const iosRow =", "    const presence =")+
  part("    const labels = \x60\n              \x24{acc.groupName ?", "  for (const ext of getDirectListExternalAgents(state))").trimEnd().slice(0,-1);
const escape=v=>String(v).replaceAll("&","&amp;").replaceAll("<","&lt;").replaceAll(">","&gt;");
let checks=0;
for(const platform of ["ios","android"]) for(const pid of ["muse","dot"])
for(const mode of ["normal","selected","offline","long","unread"]) {
  const alias="very-long-account-<alias>@example.invalid";
  const env={state:{platform},switchingKey:null,viewMode:"provider",isSameKey:(a)=>a!==null,
    acc:{uuid:"one",providerId:pid,alias,groupName:mode==="long"?"Group".repeat(16):""},
    prov:{},presence:{state:mode==="offline"?"offline":"online"},sidebarQuota:{},entries:[],
    resolveAccountAvatarUrl:()=>pid==="dot"?"/logos/dot.png":null,
    renderProviderLogo:()=>'<img src="/logos/dot.png">',computeAvatarText:()=>"M",
    isSelected:mode==="selected",isAlertSub:mode==="offline",renderVideoCooldownPillHtml:()=>" ",
    renderSidebarQuotaStrip:()=>'<div class="wx-quota-strip"><span class="wx-quota-text">Credits 4021.7682975000</span></div>',
    localizeProviderShortName:()=>pid,t:s=>s,tHtml:s=>s,escapeHtml:escape,lightweight:pid==="dot",id:"entry",pinned:false,
    latestDirectTs:123,activityMs:123,selKey:"one",unread:mode==="unread"?1:0,
    renderUnreadBadgeHtml:()=>"<b>1</b>",renderPresencePip:()=>"<i></i>",localizeAccountAlias:x=>x,
    timeText:"07:53",preview:"⏰ sample ".repeat(20),canDragMobChatRow:()=>mode!=="selected",ICON_GRIP_SIX:"·",ICON_TRASH:"×"};
  vm.runInNewContext(rowSource,env);
  assert.equal(env.entries.length,1);
  const html=env.entries[0].html;
  assert.match(html,/&lt;alias&gt;/);
  assert.equal(html.includes("is-selected"),mode==="selected");
  assert.equal(html.includes("wx-mob-del-btn"),mode==="offline");
  assert.equal(html.includes("wx-micro-badge"),platform!=="ios");
  assert.equal(/wx-mob-chat-row active/.test(html),platform!=="ios");
  assert.equal(html.includes("yee-account-meta"),platform==="ios");
  assert.equal(html.split("wx-brand-tag").length,2);
  if(platform==="ios"){
    assert.ok(html.indexOf("wx-chat-time")<html.indexOf("wx-chat-preview"));
    assert.ok(html.indexOf("wx-chat-preview")<html.indexOf("wx-brand-tag"));
    assert.equal(html.split("/logos/dot.png").length-1,pid==="dot"?1:0);
  }
  checks++;
}
console.log("PASS",checks,"production account-row template cases");
