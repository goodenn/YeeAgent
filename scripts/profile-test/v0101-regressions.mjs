import fs from 'node:fs';
import assert from 'node:assert/strict';
import vm from 'node:vm';
const swift=fs.readFileSync('src-tauri/plugins/account-session/ios/Sources/AccountWebViewController.swift','utf8');
const hook=swift.match(/private static let hookInitScript = #"""\n([\s\S]*?)\n"""#/)[1];
const probe=swift.match(/private static let identityProbeJs = #"""\n([\s\S]*?)\n"""#/)[1];
const tick=()=>new Promise(resolve=>setImmediate(resolve));
function fixture({path='/', composer=true, heading='', dialog=false, responses={}}={}) {
  let calls=[];
  const location=new URL('https://muse.ai'+path);
  const el={innerText:heading,getBoundingClientRect:()=>({width:150})};
  const storage={getItem:()=>null,setItem:()=>{},removeItem:()=>{}};
  const document={readyState:'complete',body:{innerText:heading},cookie:'',activeElement:null,addEventListener(){},
    querySelectorAll(sel){if(sel.startsWith('textarea'))return composer?[el]:[]; if(sel.startsWith('h1'))return heading?[el]:[]; if(sel.startsWith('[role="dialog"]'))return dialog?[el]:[];return [];}};
  const window={location,document,fetch:async (url)=>{calls.push(String(url)); const key=new URL(url,location.origin).pathname; const [status,payload]=responses[key]||[200,{ok:true}];return new Response(JSON.stringify(payload),{status,headers:{'content-type':'application/json'}});}};
  window.top=window;
  const ctx=vm.createContext({window,location,document,localStorage:storage,sessionStorage:storage,URL,Response,console});
  vm.runInContext(hook,ctx);
  return {window,calls,read:()=>JSON.parse(vm.runInContext(probe,ctx))};
}
const f=fixture({responses:{'/api/optional': [403,{}],'/api/chat/send':[200,{ok:true}]}});
await f.window.fetch('/api/optional');await tick();
assert.equal(f.window.__yeeagentProbeStopped,true);
assert.notEqual(f.window.__yeeagentRestricted,true);
await f.window.__maamVerifySession(true);
assert.equal(f.calls.length,1,'blocked auxiliary probe must not be retried');
await f.window.fetch('/api/chat/send');await tick();
assert.equal(f.read().auth,true);
assert.notEqual(f.read().securityPaused,true);
const p=fixture({responses:{'/api/client-version':[403,{}]}});
await p.window.__maamVerifySession(true); await p.window.__maamVerifySession(true);
assert.equal(p.calls.length,1);
assert.notEqual(p.read().securityPaused,true);
for(const [endpoint,status] of [['/api/auth/check',403],['/api/chat/send',429]]) {
 const q=fixture({responses:{[endpoint]:[status,{}]}});
 await q.window.fetch(endpoint);await tick();
 assert.equal(q.read().securityPaused,true);
 await q.window.__maamVerifySession(true); assert.equal(q.calls.length,1);
}
assert.notEqual(fixture({composer:false,heading:'Rate limit examples'}).read().securityPaused,true);
assert.equal(fixture({composer:false,path:'/challenge',heading:'Verify you are human'}).read().securityPaused,true);
assert.equal(fixture({composer:false,heading:'Security check',dialog:true}).read().securityPaused,true);
for (const [path,status,payload,composer] of [
  ['/api/auth/check',401,{},true], ['/api/auth/check',200,{authenticated:false},false],
  ['/api/auth/check',200,{ok:true,authenticated:false},true], ['/api/client-version',200,{},false]
]) {
  const x=fixture({composer,responses:{[path]:[status,payload]}});
  await x.window.fetch(path);await tick();await tick();
  assert.equal(x.read().auth,false,path);
  if(path==='/api/auth/check') assert.equal(x.read().loggedOut,true);
}
for (const [status,body] of [[200,{ok:false}],[200,{error:'busy',authenticated:false}],[503,{ok:false}]]) {
  const responses={'/api/auth/check':[200,{authenticated:true}]};
  const x=fixture({responses});
  await x.window.fetch('/api/auth/check');await tick();await tick();
  assert.equal(x.read().auth,true);
  responses['/api/auth/check']=[status,body];
  await x.window.fetch('/api/auth/check');await tick();await tick();
  assert.equal(x.read().auth,true);
  assert.equal(x.read().loggedOut,false);
}
assert.equal(fixture({composer:true}).read().auth,false);
assert.equal(fixture({path:'/auth/callback'}).read().loggedOut,false);
assert.equal(fixture({path:'/challenge',heading:'Verify you are human',dialog:true}).read().securityPaused,true);
const verified=fixture({responses:{'/api/auth/check':[200,{ok:true,user:{email:'test@fixture.invalid'}}]}});
await verified.window.fetch('/api/auth/check');await tick();await tick();
assert.equal(verified.read().verifiedEmail,'test@fixture.invalid');
const pause=swift.slice(swift.indexOf('private func pauseForSafety'),swift.indexOf('private var staleResetDone'));
assert.ok(!pause.includes('emitSessionLoggedOut'));
assert.ok(pause.includes('markProfilePaused'));
assert.ok(swift.includes('ProfileSafety.identityMismatch'));
const build=fs.readFileSync('src-tauri/build.rs','utf8');
const capability=JSON.parse(fs.readFileSync('src-tauri/capabilities/manager.json','utf8'));
const rust=fs.readFileSync('src-tauri/src/lib.rs','utf8');
assert.ok(build.includes('"set_provider_visibility"'));
assert.ok(capability.permissions.includes('allow-set-provider-visibility'));
assert.deepEqual(capability.webviews,['manager']);
assert.ok(fs.readFileSync('src-tauri/permissions/autogenerated/set_provider_visibility.toml','utf8').includes('commands.allow = ["set_provider_visibility"]'));
assert.match(rust,/async fn set_provider_visibility[\s\S]*?if webview.label\(\) != "manager"/);
assert.ok(rust.includes('      set_provider_visibility,'));
console.log('PASS: optional 403 does not falsify logout; no retries; auth 403, rate 429 and explicit challenge pause; manager-only ACL chain');

// Execute the actual WKWebView hook and probe, including a subsequent tick.
const mail='account@fixture.invalid';
for(const body of [{ok:true,data:{viewer:{account:{email_address:mail}}}},
  {authenticated:true,session:{user:{loginEmail:mail}}},{ok:true,current_user:{account_email:mail}}]) {
  const x=fixture({responses:{'/api/auth/check':[200,body]}});
  await x.window.fetch(new URL('https://muse.ai/api/auth/check'));await tick();await tick();
  assert.equal(x.read().verifiedEmail,mail);
  assert.equal(x.read().verifiedEmail,mail);
}
const viewer=fixture({responses:{'/api/auth/check':[200,{ok:true}],'/api/chat/send':[200,{user:{email:mail}}]}});
await viewer.window.fetch('/api/chat/send');await tick();await tick();
viewer.window.__next_f=[[1,'1:{"messages":[{"viewer":{"email":"wrong@fixture.invalid"}}]}\n2:{"viewer":'],[1,JSON.stringify({contact_email:mail})+'}\n']];
assert.equal(viewer.read().displayHint,mail);
assert.equal(viewer.read().verifiedEmail,'');
const none=fixture({heading:mail});
await none.window.fetch('/api/auth/check');await tick();await tick();
none.window.__next_f=[[1,'1:{"messages":[{"user":{"email":"wrong@fixture.invalid"}}]}\n']];
assert.equal(none.read().displayHint,'');
assert.equal(none.read().verifiedEmail,'');
const oldQuery=none.window.document.querySelectorAll;
none.window.document.querySelectorAll=sel=>sel.startsWith('[data-testid="account-email"]') ?
  [{innerText:mail,closest:()=>null,getBoundingClientRect:()=>({width:125})}] : oldQuery(sel);
assert.equal(none.read().displayHint,mail);
assert.equal(none.read().verifiedEmail,'');
const script=swift.match(/private static let loginLabelScript = #"""\n([\s\S]*?)\n"""#/)[1];
for(const [domain,allow] of [['muse.ai',true],['auth.meta.com',true],['unrelated.invalid',false]]){
  const handlers={},results=[];
  vm.runInNewContext(script,{location:new URL('https://'+domain+'/login'),document:{addEventListener:(k,v)=>handlers[k]=v},
    window:{webkit:{messageHandlers:{museLabel:{postMessage:v=>results.push(v)}}}}});
  const field={value:mail,type:'email',getBoundingClientRect:()=>({width:160})};
  const form={innerText:'Log in',querySelector:()=>null,querySelectorAll:()=>[field]};
  handlers.submit?.({type:'submit',isTrusted:false,target:form});
  handlers.submit?.({type:'submit',isTrusted:true,target:{...form,querySelector:()=>({})}});
  handlers.submit?.({type:'submit',isTrusted:true,target:{...form,querySelectorAll:()=>[field,field]}});
  assert.deepEqual(results,[]);
  handlers.submit?.({type:'submit',isTrusted:true,target:form});
  assert.deepEqual(results,allow?[mail]:[]);
}
console.log('PASS: Muse nested identity, bootstrap, settings, isolated login label and chat rejection');

// 0.10.16: exercise the injected scripts, never a real login.
const request = async (ctx, path) => { await ctx.window.fetch(path); await tick(); await tick(); };
const early = fixture({responses:{'/api/me':[200,{user:{email:mail}}]}});
await request(early,'/api/me');
assert.equal(early.window.__yeeagentVerifiedEmail,undefined);
await request(early,'/api/auth/check');
assert.equal(early.read().displayHint,mail);
assert.equal(early.read().verifiedEmail,'');
await request(early,'/api/me');
assert.equal(early.read().verifiedEmail,mail);
const late = fixture();
await request(late,'/api/auth/check');
assert.equal(late.read().displayHint,'');
late.window.__next_f=[[1,'1:'+JSON.stringify({viewer:{email:mail}})+'\n']];
assert.equal(late.read().displayHint,mail);
assert.deepEqual(late.calls,['/api/auth/check']);
const other = fixture();
await request(other,'/api/auth/check');
assert.equal(other.read().displayHint,'');
const logoutResponses={'/api/me':[200,{email:mail}],'/api/auth/check':[401,{}]};
const logout=fixture({responses:logoutResponses});
await request(logout,'/api/me'); await request(logout,'/api/auth/check');
logoutResponses['/api/auth/check']=[200,{ok:true}];
await request(logout,'/api/auth/check');
assert.equal(logout.read().displayHint,'');
assert.equal(logout.read().verifiedEmail,'');
const injected = fixture({responses:{'/api/me':[200,{user:{email:mail}}], '/api/profile':[200,{error:'busy',email:mail}]}});
await request(injected,'/api/auth/check');
for (const url of ['/api/me?user=other','/api/profile','https://unrelated.invalid/api/me']) {
  await request(injected,url);
  assert.equal(injected.read().verifiedEmail,'');
}
for (const section of ['messages','contacts','share','members']) {
  const ctx=fixture();
  await request(ctx,'/api/auth/check');
  ctx.window.__next_f=[[1,'1:'+JSON.stringify({[section]:[{viewer:{email:mail}}]})+'\n']];
  assert.equal(ctx.read().displayHint,'');
  assert.equal(ctx.read().verifiedEmail,'');
}
console.log('PASS Muse early label, late viewer, explicit confirmation, logout, isolated accounts and unrelated identity rejection');
