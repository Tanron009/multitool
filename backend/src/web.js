// The web version of the app, served by the Worker itself (same address, so no CORS and nothing else to host).
//
// The page holds no recipes. It asks the Worker for them with the app token the person types in once
// (kept in this browser's localStorage). Pieces:
//   APP_HTML      the whole single-page app (CSS + JS inline)
//   MANIFEST      web app manifest, so "Add to Home Screen" gives a proper full-screen app
//   SERVICE_WORKER keeps the app shell and cover pictures for offline use
//
// The client script below must not contain backticks or "${": it lives inside a String.raw template.

const CSS = String.raw`
:root{
  --bg:#FBF6EE;--card:#FFFFFF;--accent:#E8553D;--saffron:#F4B942;--sage:#5E8B6A;--ink:#2A211B;--soft:#7A6E65;
  --pink:#D6456B;--line:rgba(42,33,27,.09);--shadow:0 6px 14px rgba(0,0,0,.07);--shadow-s:0 4px 10px rgba(0,0,0,.06);
  --serif:ui-serif,"New York",Georgia,"Times New Roman",serif;
  --sans:-apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,"Segoe UI",Roboto,sans-serif;
  --round:ui-rounded,"SF Pro Rounded",system-ui,-apple-system,sans-serif;
  color-scheme:light;
}
@media (prefers-color-scheme:dark){:root{
  --bg:#14110F;--card:#211D1A;--accent:#FF7A5C;--sage:#8DB596;--ink:#F5EEE6;--soft:#A89C92;--line:rgba(245,238,230,.1);
  --shadow:0 6px 14px rgba(0,0,0,.35);--shadow-s:0 4px 10px rgba(0,0,0,.3);color-scheme:dark;}}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html{background:var(--bg)}
body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.4 var(--sans);-webkit-text-size-adjust:100%;
  min-height:100vh;min-height:100dvh}
button{font:inherit;color:inherit;background:none;border:0;padding:0;cursor:pointer}
a{color:var(--accent)}
.wrap{max-width:640px;margin:0 auto;padding:0 20px;padding-left:max(20px,env(safe-area-inset-left));padding-right:max(20px,env(safe-area-inset-right))}
.serif{font-family:var(--serif);font-weight:700}
.press{transition:transform .15s ease,opacity .15s}
.press:active{transform:scale(.97);opacity:.9}
.ico{width:1em;height:1em;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round;vertical-align:-.12em}

/* sign-in */
.login{min-height:100dvh;display:flex;flex-direction:column;justify-content:center;gap:14px;padding:32px 24px;max-width:420px;margin:0 auto;text-align:center}
.login .badge{width:96px;height:96px;border-radius:50%;background:color-mix(in srgb,var(--accent) 12%,transparent);display:grid;place-items:center;margin:0 auto 6px;color:var(--accent);font-size:42px}
.login h1{font:700 30px/1.15 var(--serif);margin:0}
.login p{margin:0;color:var(--soft);font-size:15px}
.field{width:100%;padding:14px 18px;border-radius:999px;border:0;background:var(--card);color:var(--ink);font:inherit;box-shadow:var(--shadow-s);outline:none}
.field:focus{box-shadow:0 0 0 2px var(--accent)}
.btn{display:flex;align-items:center;justify-content:center;gap:10px;width:100%;padding:15px 18px;border-radius:20px;color:#fff;font-weight:700;
  background:linear-gradient(90deg,var(--accent),color-mix(in srgb,var(--accent) 85%,transparent));box-shadow:0 6px 12px color-mix(in srgb,var(--accent) 35%,transparent)}
.btn[disabled]{opacity:.5}
.err{color:#d33;font-size:14px;min-height:1.2em}

/* list */
.head{display:flex;align-items:flex-start;justify-content:space-between;padding-top:calc(18px + env(safe-area-inset-top));padding-bottom:4px}
.head h1{font:700 40px/1.1 var(--serif);margin:0}
.head .sub{color:var(--soft);font-size:15px;margin-top:4px;min-height:1.4em}
.circle{width:44px;height:44px;border-radius:50%;background:var(--card);box-shadow:var(--shadow-s);display:grid;place-items:center;color:var(--accent);font-size:18px;margin-top:6px}
.search{display:flex;align-items:center;gap:10px;background:var(--card);border-radius:999px;padding:12px 16px;box-shadow:var(--shadow-s);margin-top:16px;color:var(--soft)}
.search input{flex:1;min-width:0;border:0;background:none;outline:none;font:inherit;color:var(--ink)}
.search button{color:var(--soft);opacity:.7;font-size:18px}
.pills{display:flex;gap:6px;background:var(--card);border-radius:999px;padding:5px;box-shadow:var(--shadow-s);margin-top:16px}
.pill{flex:1;display:flex;align-items:center;justify-content:center;gap:6px;padding:10px 4px;border-radius:999px;font-weight:600;font-size:15px;color:var(--soft);transition:background .25s,color .25s}
.pill .n{font-size:12px;font-weight:700;padding:2px 7px;border-radius:999px;background:color-mix(in srgb,var(--soft) 15%,transparent)}
.pill.on{color:#fff;background:linear-gradient(90deg,var(--accent),color-mix(in srgb,var(--accent) 85%,transparent));box-shadow:0 4px 8px color-mix(in srgb,var(--accent) 35%,transparent)}
.pill.on .n{background:rgba(255,255,255,.25)}
.list{display:flex;flex-direction:column;gap:20px;margin-top:20px;padding-bottom:60px}
.card{position:relative;display:block;height:200px;border-radius:24px;overflow:hidden;box-shadow:var(--shadow);color:#fff;text-decoration:none;background:var(--card)}
.card .shade{position:absolute;inset:0;background:linear-gradient(180deg,transparent 50%,rgba(0,0,0,.65))}
.card .meta{position:absolute;left:0;right:0;bottom:0;padding:16px}
.card .t{font:700 21px/1.2 var(--serif);text-shadow:0 1px 6px rgba(0,0,0,.4);display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
.card .badges{display:flex;gap:6px;margin-top:8px;flex-wrap:wrap}
.glass{display:inline-flex;align-items:center;gap:5px;padding:4px 10px;border-radius:999px;background:rgba(255,255,255,.22);-webkit-backdrop-filter:blur(8px);backdrop-filter:blur(8px);font-size:12px;font-weight:600}
.card .note{position:absolute;inset:0;display:grid;place-items:center;background:rgba(0,0,0,.45);text-align:center;padding:20px;font-weight:600}
.hero{position:relative;overflow:hidden}
.card .hero{position:absolute;inset:0}
.hero img,.hero .grad{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.empty{text-align:center;padding:48px 12px;color:var(--soft)}
.empty .badge{width:96px;height:96px;border-radius:50%;background:color-mix(in srgb,var(--accent) 12%,transparent);display:grid;place-items:center;margin:0 auto 14px;color:var(--accent);font-size:38px}
.empty h2{font:700 21px/1.2 var(--serif);color:var(--ink);margin:0 0 8px}
.empty p{margin:0;font-size:15px}
.link{color:var(--accent);font-weight:600;font-size:14px}
.banner{margin-top:14px;padding:10px 14px;border-radius:16px;background:color-mix(in srgb,var(--saffron) 20%,transparent);font-size:14px}

/* detail */
.dhero{height:320px}
.dnav{position:fixed;top:0;left:0;right:0;z-index:5;display:flex;justify-content:space-between;padding:calc(10px + env(safe-area-inset-top)) 14px 0;pointer-events:none}
.dnav>*{pointer-events:auto}
.glassbtn{width:40px;height:40px;border-radius:50%;background:rgba(0,0,0,.35);-webkit-backdrop-filter:blur(10px);backdrop-filter:blur(10px);color:#fff;display:grid;place-items:center;font-size:18px}
.sheet{position:relative;margin-top:-32px;background:var(--bg);border-radius:32px 32px 0 0;padding:26px 22px 80px;max-width:640px;margin-left:auto;margin-right:auto;display:flex;flex-direction:column;gap:28px}
.shell{max-width:640px;margin:0 auto}
.title{font:700 32px/1.15 var(--serif);margin:0}
.by{color:var(--soft);font-size:15px;margin-top:8px}
.desc{margin-top:12px;opacity:.85}
.chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px;align-items:center}
.chip{display:inline-flex;align-items:center;gap:6px;padding:7px 12px;border-radius:999px;font-size:14px;font-weight:600;background:color-mix(in srgb,var(--c,var(--soft)) 14%,transparent);color:var(--c,var(--soft))}
.chip.sweet{--c:var(--pink)}.chip.sage{--c:var(--sage)}.chip.saffron{--c:#C58A12}
@media (prefers-color-scheme:dark){.chip.saffron{--c:var(--saffron)}}
.stepper{display:inline-flex;align-items:center;background:color-mix(in srgb,var(--accent) 12%,transparent);border-radius:999px;color:var(--accent)}
.stepper button{width:40px;height:40px;font-size:16px;display:grid;place-items:center}
.stepper button[disabled]{opacity:.3}
.stepper .v{min-width:58px;text-align:center;line-height:1.1}
.stepper .v b{display:block;font-size:15px}.stepper .v span{font-size:11px}
.small{font-size:12.5px;color:var(--soft);margin-top:10px;display:flex;align-items:center;gap:6px}
.cook{margin-top:4px}
h2.sec{font:700 24px/1.2 var(--serif);margin:0}
.sechead{display:flex;align-items:baseline;gap:12px;margin-bottom:14px}
.sechead .sp{flex:1}.sechead .c{font-size:13px;font-weight:600;color:var(--soft)}.sechead button{font-size:13px;font-weight:600;color:var(--accent)}
.fade{transition:opacity .2s}.fade.busy{opacity:.45}
.ings{background:var(--card);border-radius:24px;box-shadow:var(--shadow);padding:6px 14px}
.ing{display:flex;gap:14px;align-items:flex-start;width:100%;text-align:left;padding:12px 0;border-bottom:1px solid var(--line)}
.ing:last-child{border-bottom:0}
.ing .box{flex:none;width:24px;height:24px;border-radius:50%;border:2px solid color-mix(in srgb,var(--soft) 60%,transparent);display:grid;place-items:center;color:transparent;margin-top:1px;transition:all .25s}
.ing.on .box{background:var(--accent);border-color:var(--accent);color:#fff;transform:scale(1.08)}
.ing .tx{min-width:0}
.ing .a{font-weight:700;color:var(--accent);margin-right:6px}
.ing.on .l{text-decoration:line-through;opacity:.4}
.ing .was{font-size:12.5px;color:var(--soft)}.ing .nt{font-size:14px;color:var(--soft)}
.stepcard{background:var(--card);border-radius:22px;box-shadow:var(--shadow);padding:16px;display:flex;gap:14px;cursor:pointer;margin-bottom:14px;transition:opacity .25s}
.stepcard.on{opacity:.55}
.num{flex:none;width:34px;height:34px;border-radius:50%;background:var(--accent);color:#fff;display:grid;place-items:center;font:700 17px var(--serif)}
.stepcard.on .num{background:var(--sage)}
.stepcard h3{margin:0 0 6px;font-size:17px;font-weight:600}
.stepcard p{margin:0;opacity:.88;white-space:pre-line}
.tips{background:color-mix(in srgb,var(--saffron) 14%,transparent);border-radius:22px;padding:18px}
.tips h3{margin:0 0 10px;color:#C58A12;font-size:17px}
@media (prefers-color-scheme:dark){.tips h3{color:var(--saffron)}}
.tips p{margin:0 0 10px}.tips p:last-child{margin:0}
.miss{color:var(--soft);font-size:14px}.miss b{display:block;margin-bottom:6px;font-size:15px}
.tools{display:flex;gap:10px;flex-wrap:wrap}
.tool{display:inline-flex;align-items:center;gap:8px;padding:10px 16px;border-radius:999px;background:var(--card);box-shadow:var(--shadow-s);font-size:14px;font-weight:600;color:var(--accent);text-decoration:none}

/* cook mode */
.cm{position:fixed;inset:0;z-index:20;background:var(--bg);display:flex;flex-direction:column}
.cm .top{display:flex;align-items:center;gap:12px;padding:calc(10px + env(safe-area-inset-top)) 16px 8px;max-width:640px;width:100%;margin:0 auto}
.cm .top .mid{flex:1;text-align:center;font-weight:600;color:var(--soft);font-size:15px}
.cm .rb{width:40px;height:40px;border-radius:50%;background:var(--card);box-shadow:var(--shadow-s);display:grid;place-items:center;font-size:17px}
.prog{height:5px;border-radius:3px;background:color-mix(in srgb,var(--soft) 18%,transparent);margin:6px auto 0;max-width:608px;width:calc(100% - 32px);overflow:hidden}
.prog i{display:block;height:100%;border-radius:3px;background:linear-gradient(90deg,var(--accent),var(--saffron));transition:width .35s ease}
.cm .body{flex:1;overflow:auto;-webkit-overflow-scrolling:touch;padding:22px 24px 30px;max-width:640px;width:100%;margin:0 auto}
.cm .big{font:700 76px/1 var(--serif);color:var(--accent);opacity:.9}
.cm h2{font:700 32px/1.15 var(--serif);margin:6px 0 22px}
.chunks{display:flex;flex-direction:column;gap:26px}
.chunk{font:400 23px/1.45 var(--round);-webkit-user-select:none;user-select:none;-webkit-touch-callout:none}
.chunk.acc{margin:0;padding:0 0 0 14px;border-left:4px solid var(--accent);border-radius:2px}
.chunk.li{padding-left:17px;position:relative}
.chunk.li:before{content:"•";position:absolute;left:0;color:var(--accent);font-weight:700}
.w{padding:0 1px;border-radius:6px;transition:background .15s}
.w.am{color:var(--accent);font-weight:600}
.w.pr{background:color-mix(in srgb,var(--accent) 30%,transparent)}
.timer{margin-top:30px;display:flex;align-items:center;gap:16px;background:var(--card);border-radius:24px;box-shadow:var(--shadow);padding:16px 18px}
.timer .pp{flex:none;width:56px;height:56px;border-radius:50%;background:var(--saffron);color:#2A211B;display:grid;place-items:center;font-size:22px}
.timer .dg{font:700 40px/1 var(--round);font-variant-numeric:tabular-nums;letter-spacing:-.5px}
.timer .lb{font-size:13px;color:var(--soft);margin-top:4px}
.timer.done .dg{color:var(--sage)}
.cm .bottom{display:flex;gap:12px;padding:12px 20px calc(14px + env(safe-area-inset-bottom));max-width:640px;width:100%;margin:0 auto}
.cm .back{width:58px;flex:none;border-radius:20px;background:var(--card);box-shadow:var(--shadow-s);display:grid;place-items:center;font-size:20px}
.cm .back[disabled]{opacity:.35}
.cm .btn.sage{background:linear-gradient(90deg,var(--sage),color-mix(in srgb,var(--sage) 85%,transparent));box-shadow:0 6px 12px color-mix(in srgb,var(--sage) 35%,transparent)}
.cm .btn{width:auto;flex:1}
.drawer{position:fixed;inset:0;z-index:30;background:rgba(0,0,0,.4);display:flex;align-items:flex-end;justify-content:center}
.drawer .in{background:var(--bg);width:100%;max-width:640px;max-height:80dvh;overflow:auto;border-radius:28px 28px 0 0;padding:22px 22px calc(26px + env(safe-area-inset-bottom))}
.drawer h3{font:700 22px/1.2 var(--serif);margin:0 0 8px}
.drawer .mean{font-size:18px;line-height:1.45}
.drawer .x{float:right;color:var(--soft);font-size:20px}
.toast{position:fixed;left:50%;bottom:calc(24px + env(safe-area-inset-bottom));transform:translateX(-50%);background:var(--ink);color:var(--bg);padding:10px 18px;border-radius:999px;font-size:14px;font-weight:600;z-index:40;max-width:90vw;text-align:center}
.spin{width:30px;height:30px;border-radius:50%;border:4px solid color-mix(in srgb,var(--accent) 20%,transparent);border-top-color:var(--accent);animation:sp .8s linear infinite;margin:60px auto}
@keyframes sp{to{transform:rotate(360deg)}}
@media (prefers-reduced-motion:reduce){*{transition:none!important;animation-duration:.01ms!important}}
:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
`;

const JS = String.raw`
(function(){
"use strict";
var ROOT=document.getElementById("app");
var TOKEN_KEY="rs_token";
var GRADS=[["#FF9A5C","#E8553D"],["#F4B942","#E8853D"],["#7BC4A0","#3E8E6F"],["#B28DFF","#6B5BD6"],["#FF8FA3","#D6456B"],["#6CC1E8","#3A7BD5"]];
var ICONS={
 fork:'<path d="M7 3v8a2 2 0 0 0 2 2v8M11 3v8a2 2 0 0 1-2 2M9 3v8M17 3c-2 2-3 5-3 8h3v10"/>',
 cake:'<path d="M4 20h16v-6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2zM4 16c2 1.5 4 1.5 6 0s4-1.5 6 0 3 1 4 0M12 12V8M12 5.5v.01"/>',
 grid:'<rect x="4" y="4" width="6.5" height="6.5" rx="1.5"/><rect x="13.5" y="4" width="6.5" height="6.5" rx="1.5"/><rect x="4" y="13.5" width="6.5" height="6.5" rx="1.5"/><rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.5"/>',
 search:'<circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/>',
 x:'<path d="M6 6l12 12M18 6L6 18"/>',
 back:'<path d="M15 5l-7 7 7 7"/>',
 plus:'<path d="M12 5v14M5 12h14"/>',
 minus:'<path d="M5 12h14"/>',
 play:'<path d="M7 4l13 8-13 8z" fill="currentColor"/>',
 pause:'<path d="M8 5v14M16 5v14" stroke-width="3.5"/>',
 clock:'<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
 flame:'<path d="M12 3c1 4 5 5 5 10a5 5 0 0 1-10 0c0-2 1-3 2-4 0 2 1 3 2 3 0-3-1-5 1-9z"/>',
 hour:'<path d="M6 3h12M6 21h12M7 3c0 5 5 6 5 9s-5 4-5 9M17 3c0 5-5 6-5 9s5 4 5 9"/>',
 people:'<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c0-3.5 3-6 6.5-6s6.5 2.5 6.5 6M16 4.5a3.5 3.5 0 0 1 0 7M18 14.5c2 .8 3.5 2.8 3.5 5.5"/>',
 check:'<path d="M5 12.5l4.5 4.5L19 7"/>',
 timer:'<circle cx="12" cy="13" r="8"/><path d="M12 9v4l2.5 2M9.5 2.5h5"/>',
 bulb:'<path d="M9 18h6M10 21h4M12 3a6 6 0 0 0-3.5 10.9c.7.6 1 1.3 1 2.1h5c0-.8.3-1.5 1-2.1A6 6 0 0 0 12 3z"/>',
 share:'<path d="M12 15V3M8 7l4-4 4 4M5 12v7a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-7"/>',
 list:'<path d="M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01" stroke-width="3"/>',
 link:'<path d="M14 4h6v6M20 4l-9 9M18 14v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h5"/>',
 sparkle:'<path d="M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z"/>',
 download:'<path d="M12 3v12M8 11l4 4 4-4M5 21h14"/>',
 pin:'<path d="M12 21s-6-5.5-6-10a6 6 0 0 1 12 0c0 4.5-6 10-6 10z"/><circle cx="12" cy="11" r="2"/>',
 refresh:'<path d="M20 11a8 8 0 0 0-14.5-4M4 4v4h4M4 13a8 8 0 0 0 14.5 4M20 20v-4h-4"/>',
 warn:'<path d="M12 3l10 18H2zM12 10v5M12 18v.01"/>',
 key:'<circle cx="8" cy="15" r="4"/><path d="M11 12l9-9M16 7l3 3"/>'
};
function ico(n){return '<svg class="ico" viewBox="0 0 24 24" aria-hidden="true">'+ICONS[n]+'</svg>';}
function esc(s){return String(s==null?"":s).replace(/[&<>"']/g,function(c){return {"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c];});}
function $(s,r){return (r||document).querySelector(s);}

// ---------- storage ----------
function lsGet(k){try{return localStorage.getItem(k);}catch(e){return null;}}
function lsSet(k,v){try{localStorage.setItem(k,v);}catch(e){}}
function lsDel(k){try{localStorage.removeItem(k);}catch(e){}}
var token=lsGet(TOKEN_KEY)||"";

var idbP=null;
function idb(){
  if(idbP)return idbP;
  idbP=new Promise(function(res,rej){
    if(!window.indexedDB){rej(new Error("no idb"));return;}
    var r=indexedDB.open("recipeshare",1);
    r.onupgradeneeded=function(){var d=r.result;d.createObjectStore("recipes",{keyPath:"id"});d.createObjectStore("kv");};
    r.onsuccess=function(){res(r.result);};
    r.onerror=function(){rej(r.error);};
  });
  return idbP;
}
function idbDo(store,mode,fn){
  return idb().then(function(db){return new Promise(function(res,rej){
    var tx=db.transaction(store,mode);var s=tx.objectStore(store);var out=fn(s);
    tx.oncomplete=function(){res(out&&out.result!==undefined?out.result:undefined);};
    tx.onerror=function(){rej(tx.error);};tx.onabort=function(){rej(tx.error);};
  });});
}
function idbGet(store,key){return idbDo(store,"readonly",function(s){return s.get(key);}).catch(function(){return undefined;});}
function idbAll(store){return idbDo(store,"readonly",function(s){return s.getAll();}).catch(function(){return [];});}
function idbPut(store,val,key){return idbDo(store,"readwrite",function(s){return key===undefined?s.put(val):s.put(val,key);}).catch(function(){});}

// ---------- api ----------
function api(path,opts){
  opts=opts||{};
  var h={"authorization":"Bearer "+token};
  if(opts.body)h["content-type"]="application/json";
  return fetch(path,{method:opts.method||"GET",headers:h,body:opts.body?JSON.stringify(opts.body):undefined}).then(function(r){
    if(r.status===401){var e=new Error("unauthorized");e.code=401;throw e;}
    if(!r.ok){var er=new Error("http "+r.status);er.code=r.status;throw er;}
    return r.json();
  });
}

// ---------- helpers ----------
function hashIndex(seed){
  var h=5381n;
  for(var ch of String(seed)){h=BigInt.asIntN(64,h*33n+BigInt(ch.codePointAt(0)));}
  return Number((h&0x7FFFFFFFFFFFFFFFn)%6n);
}
function gradCss(seed){var g=GRADS[hashIndex(seed)];return "linear-gradient(135deg,"+g[0]+","+g[1]+")";}
function heroHtml(item,cls){
  var cover="/recipes/"+encodeURIComponent(item.id)+"/cover";
  var ext=item.thumbnail||(item.source&&item.source.thumbnail)||"";
  return '<div class="hero '+(cls||"")+'"><div class="grad" style="background:'+gradCss(item.id)+'"></div>'+
    '<img alt="" loading="lazy" decoding="async" src="'+esc(cover)+'" data-ext="'+esc(ext)+'"></div>';
}
function wireImages(root){
  Array.prototype.forEach.call(root.querySelectorAll("img[data-ext]"),function(img){
    img.addEventListener("error",function(){
      var ext=img.getAttribute("data-ext");
      if(ext&&!img.dataset.tried){img.dataset.tried="1";img.removeAttribute("data-ext");img.src=ext;}
      else img.style.display="none";
    });
  });
}
function titleOf(x){return x.title||"Untitled recipe";}
function toast(msg){
  var t=document.createElement("div");t.className="toast";t.textContent=msg;document.body.appendChild(t);
  setTimeout(function(){t.remove();},2600);
}
function plainText(r){
  var o=[titleOf(r)];
  if(r.source&&r.source.author)o.push("by "+r.source.author);
  if(r.servings)o.push("Serves "+r.servings);
  o.push("","Ingredients");
  (r.ingredients||[]).forEach(function(i){o.push("- "+[i.amount,i.item].filter(Boolean).join(" ")+(i.note?" ("+i.note+")":""));});
  o.push("","Method");
  (r.steps||[]).forEach(function(s,n){o.push((n+1)+". "+[s.title,s.detail].filter(Boolean).join(": "));});
  if(r.tips&&r.tips.length){o.push("","Tips");r.tips.forEach(function(t){o.push("- "+t);});}
  if(r.source&&r.source.url)o.push("","Original: "+r.source.url);
  return o.join("\n");
}
function fmtSecs(s){s=Math.max(0,Math.round(s));var m=Math.floor(s/60),x=s%60;return (m<10?"0":"")+m+":"+(x<10?"0":"")+x;}

// ---------- state ----------
var items=[];          // list summaries
var filter="all";
var query="";
var loaded=false;
var listError="";
var offline=false;
var keptIds={};        // ids with an offline copy
var cleanup=null;

function setView(html){ROOT.innerHTML=html;}

// ---------- login ----------
function showLogin(msg){
  document.body.classList.remove("detail");
  setView('<form class="login" id="lf"><div class="badge">'+ico("fork")+'</div><h1>Your cookbook</h1>'+
   '<p>Type the app token once. This browser remembers it, so you will not need it again.</p>'+
   '<input class="field" id="tk" type="password" autocomplete="current-password" autocapitalize="off" autocorrect="off" spellcheck="false" placeholder="App token" aria-label="App token">'+
   '<div class="err" id="le">'+esc(msg||"")+'</div>'+
   '<button class="btn press" type="submit">Open my recipes</button></form>');
  $("#lf").addEventListener("submit",function(e){
    e.preventDefault();
    var v=$("#tk").value.trim();if(!v)return;
    token=v;$("#le").textContent="Checking…";
    api("/recipes").then(function(list){lsSet(TOKEN_KEY,token);items=list;loaded=true;offline=false;idbPut("kv",list,"list");go();})
    .catch(function(err){token="";$("#le").textContent=err.code===401?"That token is not right. Check it and try again.":"Could not reach the server. Check your connection.";});
  });
}

// ---------- list ----------
function counts(){
  var c={all:0,savory:0,sweet:0};
  items.forEach(function(i){if(i.status==="done"){c.all++;if(i.category==="savory")c.savory++;if(i.category==="sweet")c.sweet++;}});
  return c;
}
function visible(){
  var q=query.trim().toLowerCase();
  return items.filter(function(i){
    if(filter!=="all"){
      var ok=i.status==="processing"||(i.status==="done"&&i.category===filter);
      if(!ok)return false;
    }
    if(q&&!(i.title||"").toLowerCase().includes(q))return false;
    return true;
  });
}
function subtitle(){
  if(!loaded)return "&nbsp;";
  if(!items.length)return "Nothing saved yet";
  var n=counts()[filter];
  var w=filter==="all"?"recipe":filter+" recipe";
  return n+" "+w+(n===1?"":"s")+" saved";
}
function cardHtml(i){
  var badges="";
  if(i.status==="done"){
    if(i.category==="sweet")badges+='<span class="glass">'+ico("cake")+' Sweet</span>';
    else if(i.category==="savory")badges+='<span class="glass">'+ico("fork")+' Savory</span>';
    if(keptIds[i.id])badges+='<span class="glass">'+ico("download")+' Saved here</span>';
  }
  var note="";
  if(i.status==="processing")note='<div class="note"><div>Importing…</div></div>';
  if(i.status==="failed")note='<div class="note"><div>'+ico("warn")+' Could not save this one</div></div>';
  var href=i.status==="done"?'href="#/r/'+encodeURIComponent(i.id)+'"':'role="presentation"';
  return '<a class="card press" '+href+'>'+heroHtml(i)+'<div class="shade"></div>'+note+
    '<div class="meta"><div class="t">'+esc(titleOf(i))+'</div><div class="badges">'+badges+'</div></div></a>';
}
function pillHtml(f,label,icon,c){
  return '<button class="pill'+(filter===f?" on":"")+'" data-f="'+f+'">'+ico(icon)+' '+label+' <span class="n">'+c[f]+'</span></button>';
}
function renderList(keepSearchFocus){
  if(!token)return; // signed out while a request was still on its way
  document.body.classList.remove("detail");
  var c=counts();
  var vis=visible();
  var h='<div class="wrap"><div class="head"><div><h1>Recipes</h1><div class="sub">'+subtitle()+'</div></div>'+
    '<button class="circle press" id="menu" aria-label="Backup and settings">'+ico("download")+'</button></div>';
  if(offline)h+='<div class="banner">You are offline. Showing the copy saved on this device.</div>';
  else if(listError)h+='<div class="banner">'+esc(listError)+'</div>';
  if(items.length>2)h+='<div class="search">'+ico("search")+'<input id="q" type="search" enterkeyhint="search" autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false" placeholder="Search your recipes" aria-label="Search your recipes" value="'+esc(query)+'">'+(query?'<button id="qx" aria-label="Clear search">'+ico("x")+'</button>':"")+'</div>';
  if(items.length)h+='<div class="pills">'+pillHtml("all","All","grid",c)+pillHtml("savory","Savory","fork",c)+pillHtml("sweet","Sweet","cake",c)+'</div>';
  if(!items.length&&loaded){
    h+='<div class="empty"><div class="badge">'+ico("fork")+'</div><h2>Your cookbook is empty</h2><p>Save a recipe from TikTok or Instagram with the app and it shows up here.</p></div>';
  }else if(!vis.length&&loaded){
    var s=query.trim();
    h+='<div class="empty"><div class="badge">'+ico(s?"search":"fork")+'</div><h2>'+(s?'No matches for "'+esc(s)+'"':"No "+filter+" recipes yet")+'</h2><p>'+(s?"Check the spelling, or switch the filter above.":"Recipes saved before sorting existed appear under All.")+'</p></div>';
  }
  h+='<div class="list">'+vis.map(cardHtml).join("")+'</div></div>';
  var active=document.activeElement&&document.activeElement.id==="q";
  var pos=active?document.activeElement.selectionStart:0;
  var sy=window.scrollY;
  setView(h);
  window.scrollTo(0,sy);
  wireImages(ROOT);
  var qi=$("#q");
  if(qi){
    qi.addEventListener("input",function(){query=qi.value;renderList(true);});
    if(active||keepSearchFocus){qi.focus();try{qi.setSelectionRange(pos,pos);}catch(e){}}
  }
  var qx=$("#qx");if(qx)qx.addEventListener("click",function(){query="";renderList();});
  Array.prototype.forEach.call(ROOT.querySelectorAll(".pill"),function(b){b.addEventListener("click",function(){filter=b.getAttribute("data-f");renderList();});});
  $("#menu").addEventListener("click",showMenu);
}
function loadList(){
  return api("/recipes").then(function(list){
    items=list;loaded=true;offline=false;listError="";idbPut("kv",list,"list");
  }).catch(function(err){
    if(err.code===401){token="";lsDel(TOKEN_KEY);showLogin("Your token stopped working. Type it again.");throw err;}
    return idbGet("kv","list").then(function(l){
      if(l){items=l;offline=true;}else{listError="Could not load your recipes. Check your connection.";}
      loaded=true;
    });
  });
}
function refreshKept(){
  return idbAll("recipes").then(function(all){keptIds={};all.forEach(function(r){keptIds[r.id]=1;});});
}

// ---------- backup menu ----------
function drawer(html){
  var d=document.createElement("div");d.className="drawer";d.innerHTML='<div class="in">'+html+'</div>';
  d.addEventListener("click",function(e){if(e.target===d)d.remove();});
  document.body.appendChild(d);return d;
}
function showMenu(){
  var done=items.filter(function(i){return i.status==="done";});
  var kept=done.filter(function(i){return keptIds[i.id];}).length;
  var d=drawer('<button class="x" aria-label="Close">'+ico("x")+'</button><h3>Keep your recipes</h3>'+
    '<p class="mean" style="font-size:15px;color:var(--soft);margin:0 0 16px">'+kept+" of "+done.length+' recipes are saved on this device, so they open without internet. A backup file holds every recipe as text.</p>'+
    '<div style="display:flex;flex-direction:column;gap:12px">'+
    '<button class="btn press" id="keep">'+ico("download")+' Keep a copy on this device</button>'+
    '<button class="btn press" id="exp" style="background:var(--card);color:var(--accent);box-shadow:var(--shadow-s)">'+ico("share")+' Download backup file (.json)</button>'+
    '<button class="btn press" id="out" style="background:none;color:var(--soft);box-shadow:none;font-weight:600">Sign out of this browser</button></div>'+
    '<div id="prog" class="small" style="margin-top:14px"></div>');
  $(".x",d).addEventListener("click",function(){d.remove();});
  $("#keep",d).addEventListener("click",function(){keepAll($("#prog",d)).then(function(){refreshKept().then(function(){if(!location.hash||location.hash==="#/")renderList();});});});
  $("#exp",d).addEventListener("click",function(){exportAll($("#prog",d));});
  $("#out",d).addEventListener("click",function(){
    token="";lsDel(TOKEN_KEY);d.remove();showLogin("");
  });
}
function fetchAllDone(progress,label){
  var done=items.filter(function(i){return i.status==="done";});
  var out=[];var n=0;var failed=0;
  function next(){
    if(n>=done.length)return Promise.resolve({recipes:out,failed:failed});
    var it=done[n++];
    progress.textContent=label+" "+n+" of "+done.length+"…";
    return api("/recipes/"+encodeURIComponent(it.id)).then(function(r){out.push(r);}).catch(function(e){if(e.code===401)throw e;failed++;}).then(next);
  }
  return next();
}
function keepAll(el){
  return fetchAllDone(el,"Saving").then(function(res){
    var puts=res.recipes.map(function(r){
      var done=r.status==="done";
      return done?idbPut("recipes",r):Promise.resolve();
    });
    var covers=res.recipes.map(function(r){return fetch("/recipes/"+encodeURIComponent(r.id)+"/cover").catch(function(){});});
    return Promise.all(puts.concat(covers)).then(function(){
      el.textContent="Saved "+res.recipes.length+" recipes on this device"+(res.failed?" ("+res.failed+" could not be read)":".");
    });
  }).catch(function(e){el.textContent=e.code===401?"Your token stopped working.":"Could not finish. Check your connection and try again.";});
}
function exportAll(el){
  return fetchAllDone(el,"Reading").then(function(res){
    var payload={app:"recipeshare",exported_at:new Date().toISOString(),count:res.recipes.length,recipes:res.recipes};
    var blob=new Blob([JSON.stringify(payload,null,2)],{type:"application/json"});
    var name="recipes-"+new Date().toISOString().slice(0,10)+".json";
    var file=null;try{file=new File([blob],name,{type:"application/json"});}catch(e){}
    el.textContent="";
    if(file&&navigator.canShare&&navigator.canShare({files:[file]})){
      el.innerHTML='<button class="tool press" id="sv">'+ico("share")+' Save the file ('+res.recipes.length+' recipes)</button>';
      $("#sv",el).addEventListener("click",function(){navigator.share({files:[file],title:name}).catch(function(){});});
      return;
    }
    var a=document.createElement("a");a.href=URL.createObjectURL(blob);a.download=name;document.body.appendChild(a);a.click();
    setTimeout(function(){a.remove();URL.revokeObjectURL(a.href);},4000);
    el.textContent="Downloaded "+res.recipes.length+" recipes"+(res.failed?" ("+res.failed+" could not be read)":".");
  }).catch(function(e){el.textContent=e.code===401?"Your token stopped working.":"Could not finish. Check your connection and try again.";});
}

// ---------- detail ----------
var cur=null;   // {id, base, shown, servings, checked, done}
function loadRecipe(id,servings){
  var q=servings?"?servings="+servings:"";
  return api("/recipes/"+encodeURIComponent(id)+q);
}
function getRecipe(id){
  return loadRecipe(id).then(function(r){offline=false;return r;}).catch(function(err){
    if(err.code===401)throw err;
    return idbGet("recipes",id).then(function(r){if(r){offline=true;return r;}throw err;});
  });
}
function renderDetail(){
  var s=cur;var r=s.shown;
  document.body.classList.add("detail");
  var sh='<div class="shell"><div class="dnav"><a class="glassbtn press" href="#/" aria-label="Back to recipes">'+ico("back")+'</a>'+
    '<button class="glassbtn press" id="share" aria-label="Share recipe">'+ico("share")+'</button></div>'+
    heroHtml({id:r.id,thumbnail:r.source&&r.source.thumbnail},"dhero")+'<div class="sheet">';
  if(r.status==="processing"){
    sh+='<div class="spin"></div><p style="text-align:center;color:var(--soft)">Still importing…</p>';
  }else if(r.status==="failed"){
    sh+='<p style="color:#d9822b">'+ico("warn")+" "+esc((r.error&&r.error.message)||"Import failed.")+'</p>';
  }else{
    sh+='<div><h1 class="title">'+esc(titleOf(r))+'</h1>';
    if(r.source&&r.source.author)sh+='<div class="by">by '+esc(r.source.author)+'</div>';
    if(r.description)sh+='<div class="desc">'+esc(r.description)+'</div>';
    sh+='<div class="chips">';
    if(r.category==="sweet")sh+='<span class="chip sweet">'+ico("cake")+' Sweet</span>';
    else if(r.category==="savory")sh+='<span class="chip sage">'+ico("fork")+' Savory</span>';
    if(r.servings_base!=null&&r.servings_count!=null&&!offline){
      var n=s.servings;
      sh+='<span class="stepper" role="group" aria-label="Servings"><button id="dn" aria-label="Fewer servings"'+(n<=1?" disabled":"")+'>'+ico("minus")+'</button>'+
        '<span class="v"><b id="sv">'+n+'</b><span>'+(n===1?"serving":"servings")+'</span></span>'+
        '<button id="up" aria-label="More servings"'+(n>=48?" disabled":"")+'>'+ico("plus")+'</button></span>';
    }else if(r.servings){
      sh+='<span class="chip">'+ico("people")+' Serves '+esc(r.servings)+'</span>';
    }
    if(r.prep_minutes!=null)sh+='<span class="chip sage">'+ico("clock")+' Prep '+r.prep_minutes+' min</span>';
    if(r.cook_minutes!=null)sh+='<span class="chip saffron">'+ico("flame")+' Cook '+r.cook_minutes+' min</span>';
    if(r.prep_minutes!=null&&r.cook_minutes!=null)sh+='<span class="chip">'+ico("hour")+' Total '+(r.prep_minutes+r.cook_minutes)+' min</span>';
    sh+='</div>';
    if(r.servings_base!=null&&String(r.servings||"").toLowerCase().indexOf("estimated")>=0)sh+='<div class="small">'+ico("sparkle")+' Servings are estimated from the amounts</div>';
    var u=r.used||{},parts=[];if(u.video)parts.push("video");if(u.caption)parts.push("caption");if(u.text)parts.push("your text");
    if(parts.length)sh+='<div class="small">'+ico("sparkle")+' Read from the '+parts.join(" + ")+'</div>';
    if(offline)sh+='<div class="small">'+ico("download")+' Opened from the copy on this device</div>';
    sh+='</div>';
    sh+='<button class="btn press cook" id="cook"'+((r.steps||[]).length?"":" disabled")+'>'+ico("play")+' Start cooking</button>';
    sh+='<div class="fade'+(s.busy?" busy":"")+'" id="body" style="display:flex;flex-direction:column;gap:28px">';
    var ing=r.ingredients||[];
    if(ing.length){
      sh+='<div><div class="sechead"><h2 class="sec">Ingredients</h2><span class="sp"></span>'+(s.checked.size?'<button id="reset">Reset</button>':"")+'<span class="c">'+s.checked.size+"/"+ing.length+'</span></div><div class="ings">';
      ing.forEach(function(g,i){
        var on=s.checked.has(i);
        sh+='<button class="ing'+(on?" on":"")+'" data-i="'+i+'" aria-pressed="'+on+'"><span class="box">'+ico("check")+'</span><span class="tx"><span class="l">'+(g.amount?'<span class="a">'+esc(g.amount)+'</span> ':"")+esc(g.item)+'</span>'+
          (g.original?'<div class="was">was '+esc(g.original)+'</div>':"")+(g.note?'<div class="nt">'+esc(g.note)+'</div>':"")+'</span></button>';
      });
      sh+='</div></div>';
    }
    var st=r.steps||[];
    if(st.length){
      sh+='<div><div class="sechead"><h2 class="sec">Method</h2><span class="sp"></span><span class="c" style="font-weight:400">Tap a step to tick it off</span></div>';
      st.forEach(function(p,i){
        var on=s.done.has(i);
        sh+='<div class="stepcard'+(on?" on":"")+'" data-s="'+i+'" role="button" tabindex="0" aria-pressed="'+on+'"><div class="num">'+(on?ico("check"):(i+1))+'</div><div style="min-width:0">'+
          (p.title?'<h3>'+esc(p.title)+'</h3>':"")+(p.detail?'<p>'+esc(p.detail)+'</p>':"")+
          (p.minutes!=null?'<div style="margin-top:8px"><span class="chip saffron">'+ico("timer")+' '+p.minutes+' min</span></div>':"")+'</div></div>';
      });
      sh+='</div>';
    }
    if(r.tips&&r.tips.length){
      sh+='<div class="tips"><h3>'+ico("bulb")+' Tips</h3>'+r.tips.map(function(t){return '<p>'+esc(t)+'</p>';}).join("")+'</div>';
    }
    if(r.missing_info&&r.missing_info.length){
      sh+='<div class="miss"><b>Not stated in the source</b>'+r.missing_info.map(function(t){return '<div>• '+esc(t)+'</div>';}).join("")+'</div>';
    }
    sh+='</div>';
  }
  var url=r.source&&r.source.url;
  if(url&&/^https?:\/\//i.test(url))sh+='<div class="tools"><a class="tool press" href="'+esc(url)+'" target="_blank" rel="noopener noreferrer">'+ico("link")+' Open original post</a></div>';
  sh+='</div></div>';
  var sy=window.scrollY;
  setView(sh);window.scrollTo(0,sy);
  wireImages(ROOT);
  wireDetail();
}
function wireDetail(){
  var s=cur;
  var sb=$("#share");
  if(sb)sb.addEventListener("click",function(){
    var text=plainText(s.shown);
    if(navigator.share)navigator.share({title:titleOf(s.shown),text:text}).catch(function(){});
    else if(navigator.clipboard)navigator.clipboard.writeText(text).then(function(){toast("Recipe copied");});
  });
  var ck=$("#cook");if(ck)ck.addEventListener("click",function(){location.hash="#/r/"+encodeURIComponent(s.id)+"/cook";});
  Array.prototype.forEach.call(ROOT.querySelectorAll(".ing"),function(b){b.addEventListener("click",function(){
    var i=Number(b.getAttribute("data-i"));if(s.checked.has(i))s.checked.delete(i);else s.checked.add(i);renderDetail();
  });});
  var rs=$("#reset");if(rs)rs.addEventListener("click",function(){s.checked.clear();renderDetail();});
  Array.prototype.forEach.call(ROOT.querySelectorAll(".stepcard"),function(b){
    function tog(){var i=Number(b.getAttribute("data-s"));if(s.done.has(i))s.done.delete(i);else s.done.add(i);renderDetail();}
    b.addEventListener("click",tog);
    b.addEventListener("keydown",function(e){if(e.key==="Enter"||e.key===" "){e.preventDefault();tog();}});
  });
  var dn=$("#dn"),up=$("#up");
  if(dn)dn.addEventListener("click",function(){setServings(s.servings-1);});
  if(up)up.addEventListener("click",function(){setServings(s.servings+1);});
}
var scaleTimer=0,scaleSeq=0;
function setServings(n){
  var s=cur;if(!s||n<1||n>48||n===s.servings)return;
  s.servings=n;
  var sv=$("#sv");if(sv)sv.textContent=n;
  clearTimeout(scaleTimer);
  if(n===s.base.servings_count){s.shown=s.base;renderDetail();return;}
  if(s.cache[n]){s.shown=s.cache[n];renderDetail();return;}
  s.busy=true;var b=$("#body");if(b)b.classList.add("busy");
  var seq=++scaleSeq;
  scaleTimer=setTimeout(function(){
    loadRecipe(s.id,n).then(function(r){
      if(seq!==scaleSeq||cur!==s)return;
      s.cache[n]=r;s.shown=r;s.busy=false;renderDetail();
    }).catch(function(){
      if(seq!==scaleSeq||cur!==s)return;
      s.busy=false;s.servings=s.shown.servings_count;toast("Could not change servings");renderDetail();
    });
  },250);
}
function openRecipe(id,cook){
  if(cur&&cur.id===id){
    if(cook)openCook();else{closeCook();renderDetail();}
    return;
  }
  document.body.classList.add("detail");
  setView('<div class="spin"></div>');
  window.scrollTo(0,0);
  getRecipe(id).then(function(r){
    cur={id:id,base:r,shown:r,servings:r.servings_count,cache:{},checked:new Set(),done:new Set(),busy:false};
    renderDetail();
    if(cook)openCook();
  }).catch(function(err){
    if(err.code===401){token="";lsDel(TOKEN_KEY);showLogin("Your token stopped working. Type it again.");return;}
    setView('<div class="wrap"><div class="empty"><div class="badge">'+ico("warn")+'</div><h2>Could not open this recipe</h2><p>Check your connection, then go back and try again.</p><p style="margin-top:18px"><a class="tool" href="#/">Back to recipes</a></p></div></div>');
  });
}

// ---------- cook mode ----------
var AMOUNT_UNITS=["g","kg","ml","l","dl","cl","tbsp","tsp","cup","cups","oz","lb","tablespoon","tablespoons","teaspoon","teaspoons","pinch","cloves","clove"];
function tokensOf(text){
  var out=[],prev=false;
  text.split(/[ \n]+/).forEach(function(t){
    if(!t)return;
    var hasNum=/[0-9½¼¾⅓⅔⅛⅜⅝⅞]/.test(t);
    var bare=t.replace(/[^A-Za-z]/g,"").toLowerCase();
    var isUnit=prev&&AMOUNT_UNITS.indexOf(bare)>=0;
    out.push({t:t,am:hasNum||isUnit});
    prev=hasNum;
  });
  return out;
}
function blocksOf(step){
  if(step.blocks&&step.blocks.length)return step.blocks;
  return (step.detail||"").split(/\n+/).filter(Boolean).map(function(t){return {type:"p",text:t};});
}
var cook=null; // {i, timers:{idx:{total,end,left,run,fired}}, tick, wake}
function openCook(){
  if(!cur||!cur.shown.steps||!cur.shown.steps.length)return;
  if(!cook||cook.id!==cur.id){cook={id:cur.id,i:0,timers:{},tick:0,wake:null};}
  var d=$("#cm");
  if(!d){d=document.createElement("div");d.id="cm";d.className="cm";document.body.appendChild(d);}
  document.body.style.overflow="hidden";
  renderCook();
  requestWake();
  if(!cook.tick)cook.tick=setInterval(tickTimers,250);
}
function closeCook(){
  var d=$("#cm");if(d)d.remove();
  document.body.style.overflow="";
  if(cook){clearInterval(cook.tick);cook.tick=0;releaseWake();}
}
function requestWake(){
  try{if(navigator.wakeLock&&document.visibilityState==="visible"){navigator.wakeLock.request("screen").then(function(w){if(cook)cook.wake=w;else w.release();}).catch(function(){});}}catch(e){}
}
function releaseWake(){try{if(cook&&cook.wake){cook.wake.release();cook.wake=null;}}catch(e){}}
document.addEventListener("visibilitychange",function(){if(document.visibilityState==="visible"&&$("#cm"))requestWake();});
function timerFor(i,minutes){
  var t=cook.timers[i];
  if(!t){t=cook.timers[i]={total:minutes*60,left:minutes*60,end:0,run:false,fired:false};}
  return t;
}
function timerLeft(t){return t.run?Math.max(0,(t.end-Date.now())/1000):t.left;}
function beep(){
  try{
    var A=window.AudioContext||window.webkitAudioContext;if(!A)return;
    var c=new A(),o=c.createOscillator(),g=c.createGain();o.connect(g);g.connect(c.destination);
    o.frequency.value=880;g.gain.setValueAtTime(.2,c.currentTime);g.gain.exponentialRampToValueAtTime(.001,c.currentTime+1.2);
    o.start();o.stop(c.currentTime+1.2);
  }catch(e){}
  try{if(navigator.vibrate)navigator.vibrate([200,100,200]);}catch(e){}
}
function tickTimers(){
  if(!cook)return;
  var changed=false;
  Object.keys(cook.timers).forEach(function(k){
    var t=cook.timers[k];
    if(t.run&&timerLeft(t)<=0){t.run=false;t.left=0;if(!t.fired){t.fired=true;beep();}changed=true;}
  });
  var dg=$("#dg");
  if(dg){
    var st=cur.shown.steps[cook.i];var t=st&&st.minutes?cook.timers[cook.i]:null;
    if(t){
      var left=timerLeft(t);
      dg.textContent=left<=0&&t.fired?"Time's up":fmtSecs(left);
      var tm=$("#tm");if(tm)tm.classList.toggle("done",left<=0&&t.fired);
      var pp=$("#pp");if(pp)pp.innerHTML=t.run?ico("pause"):ico("play");
    }
  }
}
function renderCook(){
  var d=$("#cm");if(!d||!cook)return;
  var steps=cur.shown.steps;var n=steps.length;var i=cook.i;var st=steps[i];var last=i===n-1;
  var h='<div class="top"><button class="rb press" id="cx" aria-label="Close cook mode">'+ico("x")+'</button><div class="mid">Step '+(i+1)+' of '+n+'</div>'+
    '<button class="rb press" id="ci" aria-label="Ingredients">'+ico("list")+'</button></div>'+
    '<div class="prog"><i style="width:'+Math.round(((i+1)/n)*100)+'%"></i></div>'+
    '<div class="body" id="cb"><div class="big">'+(i+1)+'</div>'+(st.title?'<h2>'+esc(st.title)+'</h2>':"")+'<div class="chunks">';
  var bl=blocksOf(st);
  var ps=bl.filter(function(b){return b.type!=="li";}).length;
  bl.forEach(function(b){
    var li=b.type==="li";
    var cls="chunk"+(li?" li":"")+(!li&&ps>=2?" acc":"");
    h+='<p class="'+cls+'">'+tokensOf(b.text).map(function(t){return '<span class="w'+(t.am?" am":"")+'">'+esc(t.t)+'</span> ';}).join("")+'</p>';
  });
  h+='</div>';
  if(st.minutes){
    var t=timerFor(i,st.minutes);
    var left=timerLeft(t);var fin=t.fired&&left<=0;
    h+='<div class="timer'+(fin?" done":"")+'" id="tm"><button class="pp press" id="pp" aria-label="Start or pause the timer">'+(t.run?ico("pause"):ico("play"))+'</button><div><div class="dg" id="dg">'+(fin?"Time's up":fmtSecs(left))+'</div><div class="lb">'+st.minutes+' min timer</div></div></div>';
  }
  h+='</div><div class="bottom"><button class="back press" id="cb2"'+(i===0?" disabled":"")+' aria-label="Previous step">'+ico("back")+'</button>'+
    '<button class="btn press'+(last?" sage":"")+'" id="cn">'+(last?ico("check")+" Done, enjoy!":"Next step")+'</button></div>';
  d.innerHTML=h;
  $("#cx").addEventListener("click",function(){location.hash="#/r/"+encodeURIComponent(cur.id);});
  $("#ci").addEventListener("click",showIngredientsSheet);
  $("#cb2").addEventListener("click",function(){if(cook.i>0){cook.i--;renderCook();}});
  $("#cn").addEventListener("click",function(){
    if(last){location.hash="#/r/"+encodeURIComponent(cur.id);return;}
    cook.i++;renderCook();
  });
  var pp=$("#pp");
  if(pp)pp.addEventListener("click",function(){
    var t=timerFor(i,st.minutes);
    if(t.run){t.left=timerLeft(t);t.run=false;}
    else{if(t.left<=0){t.left=t.total;t.fired=false;}t.end=Date.now()+t.left*1000;t.run=true;
      try{var A=window.AudioContext||window.webkitAudioContext;if(A){var c=new A();c.resume&&c.resume();}}catch(e){}}
    renderCook();
  });
  wireWords(d,st);
}
function showIngredientsSheet(){
  var ing=cur.shown.ingredients||[];
  drawer('<button class="x" aria-label="Close" onclick="this.closest(\'.drawer\').remove()">'+ico("x")+'</button><h3>Ingredients</h3><div class="ings" style="box-shadow:none;padding:0">'+
    ing.map(function(g){return '<div class="ing" style="cursor:default"><span class="tx"><span class="l">'+(g.amount?'<span class="a">'+esc(g.amount)+'</span> ':"")+esc(g.item)+'</span>'+(g.note?'<div class="nt">'+esc(g.note)+'</div>':"")+'</span></div>';}).join("")+'</div>');
}
function wireWords(root,step){
  var press=null;
  var stepText=blocksOf(step).map(function(b){return b.text;}).join(" ");
  Array.prototype.forEach.call(root.querySelectorAll(".w"),function(w){
    var timer=0,sx=0,sy=0,fired=false;
    function clear(){clearTimeout(timer);timer=0;w.classList.remove("pr");}
    w.addEventListener("pointerdown",function(e){
      sx=e.clientX;sy=e.clientY;fired=false;w.classList.add("pr");
      timer=setTimeout(function(){
        fired=true;w.classList.remove("pr");
        var word=w.textContent.trim().replace(/^[^\p{L}]+|[^\p{L}]+$/gu,"");
        if(!word||/[0-9]/.test(w.textContent))return;
        if(navigator.vibrate)try{navigator.vibrate(10);}catch(x){}
        define(word,stepText,titleOf(cur.shown));
      },400);
    });
    w.addEventListener("pointermove",function(e){if(timer&&(Math.abs(e.clientX-sx)>12||Math.abs(e.clientY-sy)>12))clear();});
    ["pointerup","pointercancel","pointerleave"].forEach(function(ev){w.addEventListener(ev,clear);});
    w.addEventListener("contextmenu",function(e){e.preventDefault();});
  });
}
function define(word,step,title){
  var d=drawer('<button class="x" aria-label="Close">'+ico("x")+'</button><h3>'+esc(word)+'</h3><div class="mean" id="mean"><div class="spin" style="margin:20px auto"></div></div>');
  $(".x",d).addEventListener("click",function(){d.remove();});
  api("/define",{method:"POST",body:{word:word,step:step,title:title}}).then(function(r){
    $("#mean",d).textContent=r.meaning||"No answer.";
  }).catch(function(e){
    $("#mean",d).textContent=e.code===401?"Your token stopped working.":(navigator.onLine===false?"Meanings need internet.":"Could not look that up right now.");
  });
}

// ---------- routing ----------
function go(){
  if(!token){showLogin("");return;}
  var h=location.hash||"#/";
  var m=h.match(/^#\/r\/([^\/]+)(\/cook)?$/);
  if(!m){
    closeCook();cur=null;cook=null;
    document.title="Recipes";
    refreshKept().then(function(){renderList();});
    loadList().then(function(){return refreshKept();}).then(function(){if(!location.hash||location.hash==="#/")renderList();}).catch(function(){});
    return;
  }
  document.title="Recipe";
  var id=decodeURIComponent(m[1]);
  openRecipe(id,!!m[2]);
}
window.addEventListener("hashchange",go);
window.addEventListener("pageshow",function(e){if(e.persisted&&(!location.hash||location.hash==="#/"))go();});
document.addEventListener("visibilitychange",function(){
  if(document.visibilityState==="visible"&&token&&(!location.hash||location.hash==="#/")&&!$("#q:focus")){loadList().then(refreshKept).then(function(){if(!$("#q:focus")&&!document.querySelector(".drawer"))renderList();}).catch(function(){});}
});
window.addEventListener("online",function(){if(token&&(!location.hash||location.hash==="#/"))go();});
window.addEventListener("offline",function(){});

if("serviceWorker" in navigator){window.addEventListener("load",function(){navigator.serviceWorker.register("/sw.js").catch(function(){});});}
go();
})();
`;

export const APP_HTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Recipes</title>
<meta name="theme-color" content="#FBF6EE" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#14110F" media="(prefers-color-scheme: dark)">
<meta name="robots" content="noindex,nofollow">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="Recipes">
<meta name="apple-mobile-web-app-status-bar-style" content="default">
<link rel="manifest" href="/manifest.webmanifest">
<link rel="apple-touch-icon" href="/icon-180.png">
<link rel="icon" type="image/png" href="/icon-180.png">
<style>${CSS}</style>
</head>
<body>
<div id="app"></div>
<noscript><p style="padding:24px">This page needs JavaScript.</p></noscript>
<script>${JS}</script>
</body>
</html>
`;

export const MANIFEST = JSON.stringify({
  name: "Recipes",
  short_name: "Recipes",
  description: "Your saved recipes",
  id: "/",
  start_url: "/",
  scope: "/",
  display: "standalone",
  background_color: "#FBF6EE",
  theme_color: "#FBF6EE",
  icons: [
    { src: "/icon-180.png", sizes: "180x180", type: "image/png" },
  ],
});

// Offline support. The app shell is cached on install; covers are cached as they are seen.
// Recipe data is never cached here: it needs the token, and the page keeps its own copy in IndexedDB.
export const SERVICE_WORKER = String.raw`
var SHELL="rs-shell-v1";
var COVERS="rs-covers-v1";
self.addEventListener("install",function(e){
  e.waitUntil(caches.open(SHELL).then(function(c){return c.addAll(["/","/manifest.webmanifest","/icon-180.png"]);}).then(function(){return self.skipWaiting();}));
});
self.addEventListener("activate",function(e){
  e.waitUntil(caches.keys().then(function(keys){
    return Promise.all(keys.filter(function(k){return k!==SHELL&&k!==COVERS;}).map(function(k){return caches.delete(k);}));
  }).then(function(){return self.clients.claim();}));
});
self.addEventListener("fetch",function(e){
  var req=e.request;
  if(req.method!=="GET")return;
  var url=new URL(req.url);
  if(url.origin!==location.origin)return;
  if(/^\/recipes\/[0-9a-f-]{36}\/cover$/i.test(url.pathname)){
    e.respondWith(caches.open(COVERS).then(function(c){
      return c.match(req).then(function(hit){
        if(hit)return hit;
        return fetch(req).then(function(res){if(res.ok)c.put(req,res.clone());return res;});
      });
    }));
    return;
  }
  if(req.mode==="navigate"&&(url.pathname==="/"||url.pathname==="/app")){
    e.respondWith(fetch(req).then(function(res){
      if(res.ok){var copy=res.clone();caches.open(SHELL).then(function(c){c.put("/",copy);});}
      return res;
    }).catch(function(){return caches.match("/");}));
  }
});
`;
