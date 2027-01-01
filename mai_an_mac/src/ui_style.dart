/// The control page's styles (served at /app.css).
const uiCss = r'''
:root{
  color-scheme:dark;
  --bg:#0b0b0d; --bg2:#111114; --card:#17171a; --card2:#202024; --card3:#2a2a2f;
  --ink:#f5f5f7; --mute:#9a9aa3; --faint:#62626b;
  --line:rgba(255,255,255,.07); --line2:rgba(255,255,255,.13);
  --accent:var(--acc-d,#ffd60a); --accent-ink:var(--acc-d-ink,#151200); --accent-soft:color-mix(in srgb,var(--accent) 12%,transparent);
  --ok:#30d158; --warn:#ff9f0a; --bad:#ff453a; --blue:#0a84ff; --violet:#bf5af2; --teal:#40c8e0;
  --series:#338ced; --series-soft:rgba(51,140,237,.16); --other:#5a5a63;
  --shadow:0 1px 0 rgba(255,255,255,.04) inset,0 12px 32px rgba(0,0,0,.35);
  --r:16px; --top:56px;
}
/* Theme: Auto follows macOS; Light and Dark (data-theme, Settings → This
   Mac) override it. Dark is the base above. */
@media (prefers-color-scheme:light){
  :root:not([data-theme=dark]){color-scheme:light;
    --bg:#f4f4f7; --bg2:#ececf1; --card:#fff; --card2:#f4f4f7; --card3:#e8e8ee;
    --ink:#18181b; --mute:#6b6b74; --faint:#a3a3ad;
    --line:rgba(0,0,0,.07); --line2:rgba(0,0,0,.12);
    --accent:var(--acc-l,#e6b800); --accent-ink:var(--acc-l-ink,#151200); --accent-soft:color-mix(in srgb,var(--accent) 14%,transparent);
    --ok:#1f9d55; --warn:#c77700; --bad:#d63a2f; --blue:#0a6fd8; --violet:#8e3fc4; --teal:#0f8fa6;
    --series:#257de0; --series-soft:rgba(37,125,224,.13); --other:#c4c4cc;
    --shadow:0 1px 2px rgba(0,0,0,.04),0 10px 28px rgba(0,0,0,.06)}
}
:root[data-theme=light]{color-scheme:light;
  --bg:#f4f4f7; --bg2:#ececf1; --card:#fff; --card2:#f4f4f7; --card3:#e8e8ee;
  --ink:#18181b; --mute:#6b6b74; --faint:#a3a3ad;
  --line:rgba(0,0,0,.07); --line2:rgba(0,0,0,.12);
  --accent:var(--acc-l,#e6b800); --accent-ink:var(--acc-l-ink,#151200); --accent-soft:color-mix(in srgb,var(--accent) 14%,transparent);
  --ok:#1f9d55; --warn:#c77700; --bad:#d63a2f; --blue:#0a6fd8; --violet:#8e3fc4; --teal:#0f8fa6;
  --series:#257de0; --series-soft:rgba(37,125,224,.13); --other:#c4c4cc;
  --shadow:0 1px 2px rgba(0,0,0,.04),0 10px 28px rgba(0,0,0,.06)}
*{box-sizing:border-box}
html,body{margin:0;background:var(--bg);color:var(--ink)}
body{font:14px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",Inter,system-ui,sans-serif;-webkit-font-smoothing:antialiased;min-height:100vh}
a{color:inherit}
svg{display:block}
[hidden]{display:none!important}
.mute{color:var(--mute)} .faint{color:var(--faint)} .small{font-size:12.5px} .tiny{font-size:11.5px}
.mono{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:.92em}
.strong{font-weight:600} .num{font-variant-numeric:tabular-nums}
.ell{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0}
.row{display:flex;align-items:center;gap:12px} .row.between{justify-content:space-between} .grow{flex:1;min-width:0}
.stack>*+*{margin-top:12px}

/* ── shell ── */
.app{display:flex;flex-direction:column;min-height:100vh}
.topbar{position:sticky;top:0;z-index:20;display:flex;align-items:center;justify-content:space-between;gap:14px;min-height:var(--top);
  padding:8px 24px;background:var(--bg);
  border-bottom:1px solid var(--line)}
.top-left{display:flex;align-items:center;gap:11px;min-width:0;flex:1 1 auto}
.logo{width:30px;height:30px;border-radius:9px;background:var(--accent);display:grid;place-items:center;flex:none;text-decoration:none;
  box-shadow:0 4px 14px color-mix(in srgb,var(--accent) 22%,transparent)}
.logo svg{fill:var(--accent-ink)}
.top-title{font-size:19px;letter-spacing:-.02em;margin:0;font-weight:700;line-height:1.15;flex:0 1 auto}
.who{display:inline-flex;gap:8px;align-items:center;min-width:0;max-width:340px;padding:4px 10px;border-radius:999px;background:var(--card);border:1px solid var(--line);cursor:pointer;flex:0 1 auto;color:var(--ink);font:inherit;text-align:left;transition:border-color .15s,background .15s}
.who:hover,.who[aria-expanded=true]{border-color:var(--line2);background:var(--card2);filter:none}
.who:active{transform:none}
.who .t{font-size:12px;font-weight:600;line-height:1.15} .who .s{font-size:10.5px;color:var(--mute);line-height:1.15}
.who-trans{width:22px;height:22px;border-radius:50%;display:grid;place-items:center;flex:none;background:var(--card2);color:var(--mute)}
.who-trans svg{width:13px;height:13px}
.who-trans.usb,.who-trans.wifi{background:color-mix(in srgb,var(--ok) 15%,transparent);color:var(--ok)}
.who-trans.direct{background:color-mix(in srgb,var(--blue) 16%,transparent);color:var(--blue)}
.who-trans.relay{background:color-mix(in srgb,var(--violet) 16%,transparent);color:var(--violet)}
.who-trans.waking{background:var(--accent-soft);color:var(--accent);animation:pulse 1.5s steps(4) infinite}
.who-trans.off{background:var(--card2);color:var(--faint)}
.who-trans.filling{width:36px;border-radius:9px;background:color-mix(in srgb,var(--blue) 14%,transparent);color:var(--blue)}
.who-trans.filling svg{width:31px;height:23px;overflow:visible}
/* These can run for hours. Every frame draws the blurred bars again, without
   a graphics card a third of a processor core: so a few steps, not 60 a second. */
.who.moving .who-trans.wifi svg path:nth-child(2){animation:wifi-arc 1.4s steps(3) infinite}
.who.moving .who-trans.wifi svg path:nth-child(1){animation:wifi-arc 1.4s steps(3) .22s infinite}
.who.moving .who-trans.usb,.who.moving .who-trans.direct,.who.moving .who-trans.relay{animation:trans-glow 1.6s steps(3) infinite}
@keyframes wifi-arc{0%,100%{opacity:.3}50%{opacity:1}}
@keyframes trans-glow{0%,100%{box-shadow:0 0 0 0 transparent}50%{box-shadow:0 0 0 4px color-mix(in srgb,currentColor 20%,transparent)}}
.who-bat{display:inline-flex;align-items:center;gap:3px;flex:none;font-size:11px;font-weight:650;color:var(--mute);padding-left:2px}
.who-bat .bat-svg{width:20px;height:11px;flex:none}
.who-bat .bat-bolt{width:10px;height:10px;margin-left:-1px;flex:none;transform-box:fill-box;transform-origin:center}
.who-bat .bat-charge{transform-box:fill-box;transform-origin:left center;transform:scaleX(0);opacity:0}
.who-bat.charging{color:var(--ok)}
.who-bat.charging .bat-bolt,.tile.charging .l svg{color:var(--ok);transform-box:fill-box;transform-origin:center;animation:bolt-pulse 1.3s steps(3) infinite}
.who-bat.charging .bat-fill{animation:bat-shimmer 1.6s steps(3) infinite}
.who-bat.charging .bat-charge{animation:bat-charge-sweep 1.8s steps(4) infinite}
.who-bat.warn{color:var(--warn)} .who-bat.bad{color:var(--bad)}
@keyframes bolt-pulse{0%,100%{opacity:.45;transform:scale(.88)}50%{opacity:1;transform:scale(1.18)}}
@keyframes bat-shimmer{0%,100%{opacity:.55}50%{opacity:1}}
@keyframes bat-charge-sweep{0%{transform:scaleX(0);opacity:.45}65%{transform:scaleX(1);opacity:.22}100%{transform:scaleX(1);opacity:0}}
.meter>i.charging{position:relative;overflow:hidden;animation:bat-shimmer 1.6s steps(3) infinite}
.who-more{margin-left:0}
@media (prefers-reduced-motion:reduce){.who-trans,.who-trans *,.who-bat *,.tile.charging *,.net-ins-kv.charging *,.meter>i.charging,.dot.on{animation:none!important}}
.dot{width:8px;height:8px;border-radius:50%;background:var(--faint);flex:none}
.who-trans:not(:empty)+.dot{display:none}
.dot.on{background:var(--ok);box-shadow:0 0 0 4px color-mix(in srgb,var(--ok) 20%,transparent);animation:pulse 2.4s steps(4) infinite}
.dot.off{background:var(--bad)} .dot.busy{background:var(--accent)}
@keyframes pulse{50%{box-shadow:0 0 0 7px transparent}}
.who-pop{width:320px;max-width:calc(100vw - 16px);padding:6px}
.who-pop .who-sec{font-size:10.5px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:var(--faint);padding:6px 10px 3px}
.who-pop .mi{gap:10px;padding:8px 10px}
.who-pop .who-ico{width:28px;height:28px;border-radius:8px;display:grid;place-items:center;flex:none;background:var(--card2);color:var(--mute)}
.who-pop .who-ico svg{width:15px;height:15px}
.who-pop .who-ico.usb,.who-pop .who-ico.wifi{background:color-mix(in srgb,var(--ok) 15%,transparent);color:var(--ok)}
.who-pop .who-ico.direct{background:color-mix(in srgb,var(--blue) 16%,transparent);color:var(--blue)}
.who-pop .who-ico.relay{background:color-mix(in srgb,var(--violet) 16%,transparent);color:var(--violet)}
.who-pop .who-ico.bad{background:color-mix(in srgb,var(--bad) 14%,transparent);color:var(--bad)}
nav.top-nav{display:inline-flex;align-items:center;gap:2px;padding:3px;border-radius:999px;background:var(--card);border:1px solid var(--line2);
  box-shadow:inset 0 1px 0 rgba(255,255,255,.04);max-width:100%;overflow-x:auto;scrollbar-width:none;flex:0 1 auto;margin-left:auto}
nav.top-nav::-webkit-scrollbar{display:none}
nav.top-nav a,nav.top-nav .nav-power{display:inline-flex;align-items:center;gap:7px;padding:6px 12px;border-radius:999px;border:0;background:none;color:var(--mute);text-decoration:none;font-weight:600;font-size:13px;white-space:nowrap;flex:none;transition:color .15s,background .15s}
nav.top-nav a svg,nav.top-nav .nav-power svg{width:16px;height:16px;flex:none;opacity:.85}
nav.top-nav a:hover,nav.top-nav .nav-power:hover{color:var(--ink);background:var(--card2);filter:none}
nav.top-nav a.on,nav.top-nav .nav-power[aria-expanded=true]{color:var(--ink);background:var(--accent-soft);box-shadow:inset 0 0 0 1px color-mix(in srgb,var(--accent) 42%,transparent)}
nav.top-nav a.on svg,nav.top-nav .nav-power[aria-expanded=true] svg{color:var(--accent);opacity:1}
nav.top-nav .nav-sep{width:1px;height:18px;margin:0 3px;background:var(--line2);flex:none}
nav.top-nav .top-gear{padding:6px 10px}
nav.top-nav .top-gear .l{display:none}
nav.top-nav .nav-pins{display:contents}
@media (max-width:1500px){nav.top-nav .nav-pins a span.l{display:none}}
/* Downloads: an icon, with how many when there are any. */
nav.top-nav .dl-row-btn .count:empty{display:none}
/* One step in: the way back before the title, the pin after it. */
.crumb{display:inline-flex;align-items:center;gap:3px;color:var(--mute);text-decoration:none;font-size:13px;font-weight:600;flex:none;padding:5px 9px 5px 5px;border-radius:9px}
.crumb[hidden],.pin-btn[hidden]{display:none}
.crumb svg{width:15px;height:15px}
.crumb:hover{color:var(--ink);background:var(--card2)}
.pin-btn{all:unset;cursor:pointer;flex:none;color:var(--mute);font-size:12px;font-weight:600;padding:4px 9px;border-radius:999px;border:1px solid var(--line2);white-space:nowrap}
.pin-btn:hover{color:var(--ink);background:var(--card2)}
.crumb:focus-visible,.pin-btn:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
@media (max-width:860px){.pin-btn{display:none}}
nav.top-nav .nav-power{gap:4px;padding:6px 9px 6px 10px}
nav.top-nav .nav-power .caret{width:11px;height:11px;opacity:.7}
nav.top-nav .nav-power:active{transform:none}
.count{margin-left:2px;font-size:10.5px;font-weight:700;min-width:18px;height:18px;padding:0 6px;border-radius:99px;display:inline-grid;place-items:center;
  background:var(--card3);color:var(--ink)}
.count:empty{display:none}
.count.pip{min-width:8px;width:8px;height:8px;padding:0;font-size:0}
.count.acc{background:var(--accent);color:var(--accent-ink)} .count.bad{background:var(--bad);color:#fff}
.content{min-width:0;padding:16px 24px 86px;max-width:none;width:100%;margin:0 auto}
.page-bar{display:flex;align-items:center;justify-content:space-between;gap:12px;margin:0 0 14px;min-height:32px;flex-wrap:wrap}
.page-bar .right{margin-left:auto;display:flex;gap:8px;align-items:center;flex-wrap:wrap}
.page-bar.end-only:has(>.right:empty){display:none}
body:not([data-tools-view=metadata]) .tools-bar{display:none}
#libSub:empty{display:none} #libSub:not(:empty){margin-bottom:12px}
.page-sub{margin:0;color:var(--mute);font-size:13px;min-width:0}
#homeShelves>.card:not([hidden]):first-child,#homeShelves>.hero:not([hidden]):first-child{margin-top:4px}
@media (max-width:1180px){
  .who{max-width:210px}
  .who .s{display:none}
}
@media (max-width:1020px){
  .topbar{padding:8px 16px}
  .who{padding:4px 8px;gap:6px}
  .who>.ell{display:none}
}
@media (max-width:860px){
  :root{--top:52px}
  .topbar{gap:8px;padding:8px 12px}
  .top-title{font-size:17px}
  nav.top-nav a span.l{display:none}
  nav.top-nav a,nav.top-nav .nav-power{padding:7px 10px}
  .content{padding:12px 16px 76px}
}
.stopped .content{opacity:.4;pointer-events:none}

/* ── cards ── */
.grid{display:grid;gap:16px}
.g2{grid-template-columns:repeat(auto-fit,minmax(340px,1fr))}
.g3{grid-template-columns:repeat(auto-fit,minmax(260px,1fr))}
.g4{grid-template-columns:repeat(auto-fit,minmax(190px,1fr))}
.span2{grid-column:span 2} @media (max-width:1000px){.span2{grid-column:auto}}
.card{background:var(--card);border:1px solid var(--line);border-radius:var(--r);padding:18px;box-shadow:var(--shadow);min-width:0}
.card.flat{box-shadow:none}
.card h2{font-size:15px;margin:0;font-weight:650;letter-spacing:-.01em}
.card .head{display:flex;align-items:center;gap:10px;margin-bottom:14px}
.card .head .sub{font-size:12px;color:var(--mute)}
.card .head .right{margin-left:auto;display:flex;gap:6px;align-items:center}
.ico{width:30px;height:30px;border-radius:9px;display:grid;place-items:center;flex:none;background:var(--card2);color:var(--mute)}
.ico svg{width:16px;height:16px}
.ico.ok{background:color-mix(in srgb,var(--ok) 15%,transparent);color:var(--ok)}
.ico.warn{background:color-mix(in srgb,var(--warn) 15%,transparent);color:var(--warn)}
.ico.bad{background:color-mix(in srgb,var(--bad) 14%,transparent);color:var(--bad)}
.ico.blue{background:color-mix(in srgb,var(--blue) 15%,transparent);color:var(--blue)}
.ico.violet{background:color-mix(in srgb,var(--violet) 15%,transparent);color:var(--violet)}
.ico.acc{background:var(--accent-soft);color:var(--accent)}
.section-title{font-size:12px;font-weight:650;color:var(--mute);text-transform:uppercase;letter-spacing:.06em;margin:28px 0 10px}

/* hero */
.hero{position:relative;overflow:hidden;padding:24px;border-radius:20px;border:1px solid var(--line);
  background:radial-gradient(900px 300px at 0% 0%,var(--accent-soft),transparent 60%),var(--card);box-shadow:var(--shadow)}
.hero h2{font-size:22px;letter-spacing:-.02em;margin:0 0 4px;font-weight:700}
.hero .lede{color:var(--mute)}
.hero .phone{width:58px;height:58px;border-radius:16px;display:grid;place-items:center;flex:none;
  background:color-mix(in srgb,var(--ok) 15%,transparent);color:var(--ok)}
.hero .phone.off{background:var(--card2);color:var(--mute)}
.hero .phone svg{width:28px;height:28px}
.chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px}
.chip{display:inline-flex;align-items:center;gap:7px;padding:5px 11px;border-radius:999px;background:var(--card2);border:1px solid var(--line);font-size:12.5px;font-weight:550}
.chip svg{width:14px;height:14px;color:var(--mute)}
.pinbox{display:flex;gap:10px;margin:14px 0 4px}
.qrpair{display:flex;gap:16px;align-items:flex-start;margin-top:14px;flex-wrap:wrap}
.qrbox{width:200px;height:200px;flex:none;background:#fff;border-radius:12px;padding:8px;box-sizing:border-box}
.qrbox svg{width:100%;height:100%;display:block}
.pinbox span{width:58px;height:70px;border-radius:14px;background:var(--card2);border:1px solid var(--line2);
  display:grid;place-items:center;font:700 34px/1 ui-monospace,SFMono-Regular,Menlo,monospace}

/* stat tiles */
.tile{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:14px 16px;min-width:0;text-decoration:none;display:block}
a.tile:hover{border-color:var(--line2)}
.tile .l{font-size:12px;color:var(--mute);display:flex;align-items:center;gap:7px}
.tile .l svg{width:14px;height:14px}
.tile .v{font-size:26px;font-weight:650;letter-spacing:-.02em;margin-top:4px;line-height:1.15}
.tile .v small{font-size:13px;font-weight:500;color:var(--mute);margin-left:4px;letter-spacing:0}
.tile .d{font-size:12px;color:var(--mute);margin-top:2px}

/* meters */
.meter{height:8px;border-radius:99px;background:var(--card3);overflow:hidden;display:flex;gap:2px;margin-top:10px}
.meter>i{display:block;height:100%;background:var(--series);border-radius:99px;transition:width .35s ease}
.meter>i.ok{background:var(--ok)} .meter>i.warn{background:var(--warn)} .meter>i.bad{background:var(--bad)}
.meter>i.acc{background:var(--accent)} .meter>i.other{background:var(--other)}
.meter.thin{height:5px;margin-top:6px}
.legend{display:flex;flex-wrap:wrap;gap:6px 14px;margin-top:8px;font-size:11.5px;color:var(--mute)}
.legend span{display:inline-flex;align-items:center;gap:6px}
.legend i{width:9px;height:9px;border-radius:3px;display:inline-block}
.bar{height:6px;border-radius:99px;background:var(--card3);overflow:hidden}
.bar>i{display:block;height:100%;background:var(--accent);width:0;transition:width .35s ease;border-radius:99px}
.bar.ok>i{background:var(--ok)} .bar.blue>i{background:var(--series)}
.bar.indet>i{width:28%;animation:indet 1.3s ease-in-out infinite}
@keyframes indet{from{transform:translateX(-110%)}to{transform:translateX(390%)}}

/* buttons, inputs */
button,.btn{font:inherit;font-size:12.5px;font-weight:600;border:1px solid var(--line2);background:var(--card2);
  color:var(--ink);border-radius:10px;padding:7px 13px;cursor:pointer;white-space:nowrap;transition:filter .12s,background .12s;display:inline-flex;align-items:center;gap:6px}
button svg{width:15px;height:15px}
button:hover{filter:brightness(1.12)}
button:active{transform:translateY(.5px)}
button.primary{background:var(--accent);color:var(--accent-ink);border-color:transparent}
button.ghost{background:none;border-color:transparent;color:var(--mute);padding:5px 9px}
button.ghost:hover{color:var(--ink);background:var(--card2);filter:none}
button.danger{color:var(--bad)}
button.icon{padding:5px;border-radius:8px}
button:disabled{opacity:.45;cursor:default;filter:none}
.btns{display:flex;gap:8px;flex-wrap:wrap;align-items:center}
input[type=text],input[type=search],input[type=password],input[type=number],input[type=url],select{
  font:inherit;font-size:13px;color:var(--ink);background:var(--card2);border:1px solid var(--line2);
  border-radius:10px;padding:7px 11px;outline:none;width:100%}
select{width:auto;cursor:pointer;font-size:12.5px;font-weight:600;padding:7px 14px;border-radius:20px;border-color:transparent;background-color:color-mix(in srgb,var(--ink) 7%,transparent)}
select:hover:not(:disabled),select[aria-expanded=true]{background-color:color-mix(in srgb,var(--ink) 11%,transparent)}
/* Drawn here too: the desktop's own list box is grey on every theme. */
select:not([multiple]){-webkit-appearance:none;appearance:none;padding-right:32px;text-overflow:ellipsis;
  background-image:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12'%3E%3Cpath d='m3 4.5 3 3 3-3' fill='none' stroke='%238a8a94' stroke-width='1.6' stroke-linecap='round' stroke-linejoin='round'/%3E%3C/svg%3E");
  background-repeat:no-repeat;background-position:right 12px center;background-size:12px}
input[type=text]:focus,input[type=search]:focus,input[type=password]:focus,input[type=number]:focus,input[type=url]:focus,select:focus,textarea:focus{
  border-color:var(--accent);box-shadow:0 0 0 3px var(--accent-soft)}
input[type=range]{accent-color:var(--accent)}
/* Drawn here: WebKitGTK fills an empty box dark on a dark desktop, whatever the page's theme. */
input[type=checkbox]{-webkit-appearance:none;appearance:none;box-sizing:border-box;width:16px;height:16px;flex:none;vertical-align:middle;cursor:pointer;
  border:1.5px solid var(--mute);border-radius:5px;background:var(--card) center/12px 12px no-repeat}
input[type=checkbox]:checked,input[type=checkbox]:indeterminate{border-color:var(--accent);background-color:var(--accent)}
input[type=checkbox]:checked{background-image:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12'%3E%3Cpath d='M2.5 6.3 5 8.7l4.6-5.2' fill='none' stroke='%23151515' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'/%3E%3C/svg%3E")}
input[type=checkbox]:indeterminate{background-image:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12'%3E%3Cpath d='M3 6h6' stroke='%23151515' stroke-width='2' stroke-linecap='round'/%3E%3C/svg%3E")}
input[type=checkbox]:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
input[type=checkbox]:disabled{opacity:.45;cursor:default}
textarea{width:100%;min-height:80px;resize:vertical;font:12.5px/1.5 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;color:var(--ink);
  background:var(--card2);border:1px solid var(--line2);border-radius:10px;padding:9px 11px;outline:none}
/* One capsule and one pill, as on the phone (/js/slide.js moves it). */
.seg{--pill:color-mix(in srgb,var(--accent) 22%,transparent);--pill-edge:inset 0 0 0 1px color-mix(in srgb,var(--accent) 42%,transparent);
  position:relative;display:inline-flex;background:color-mix(in srgb,var(--ink) 7%,transparent);border-radius:20px;padding:3px;touch-action:pan-y;user-select:none;-webkit-user-select:none}
.seg button{position:relative;border:0;background:none;padding:6px 14px;border-radius:17px;color:var(--mute);font-weight:600;transition:color .16s}
.seg button:hover:not(.on){color:var(--ink)}
.seg button:focus-visible{outline:2px solid var(--accent);outline-offset:-1px}
.seg button.on{color:var(--ink);background:var(--pill);box-shadow:var(--pill-edge)}
.seg.slid button.on{background:none;box-shadow:none}
.seg.slid::before{content:"";position:absolute;left:var(--px);top:var(--py);width:var(--pw);height:var(--ph);border-radius:17px;background:var(--pill);box-shadow:var(--pill-edge);
  transition:left .22s cubic-bezier(.215,.61,.355,1),top .22s cubic-bezier(.215,.61,.355,1),width .22s cubic-bezier(.215,.61,.355,1),height .22s,background .16s}
.seg.still::before{transition:none}
.seg.held{--pill:color-mix(in srgb,var(--accent) 34%,transparent);cursor:grabbing}
.seg.held::before{transition:left .05s linear,width .05s linear,top .16s,background .16s}
.seg.held button{cursor:grabbing} .seg.held button:not(.lit){color:var(--mute)} .seg.held button.lit{color:var(--ink)}
@media (prefers-reduced-motion:reduce){.seg::before,.seg button{transition:none!important}}
.fcard{display:flex;flex-direction:column;gap:8px;min-width:0;max-width:100%}
.fcard .seg{display:flex;align-self:flex-start;max-width:100%}
.fcard .seg button{padding:7px 14px;white-space:nowrap}
.fcard .seg button.usual::after{content:"";position:absolute;left:50%;bottom:2px;width:4px;height:4px;margin-left:-2px;border-radius:50%;background:var(--accent)}
.fc-more{display:flex;align-items:center;flex-wrap:wrap;gap:4px 9px;min-height:34px;font-size:12px;color:var(--mute)}
.fc-more .fc-say{overflow-wrap:anywhere}
.fc-more .fc-say:empty{display:none}
.fc-tag{padding:1px 8px;border-radius:99px;background:var(--accent-soft);color:var(--ink);font-size:11px;font-weight:650}
.opt.fc-opt{flex-wrap:wrap}
.switch{position:relative;width:42px;height:26px;flex:none;display:inline-block}
.switch input{opacity:0;width:0;height:0;position:absolute}
.switch span{position:absolute;inset:0;background:var(--card3);border-radius:99px;transition:.18s;cursor:pointer}
.switch span::after{content:"";position:absolute;left:2px;top:2px;width:22px;height:22px;border-radius:50%;background:#fff;transition:.18s;box-shadow:0 1px 3px rgba(0,0,0,.3)}
.switch input:checked+span{background:var(--accent)}
.switch input:checked+span::after{transform:translateX(16px)}
.switch input:disabled+span{opacity:.45}
.opt{display:flex;align-items:center;justify-content:space-between;gap:16px;padding:12px 0;border-top:1px solid var(--line)}
.opt:first-child{border-top:0;padding-top:2px}
.opt .t{font-weight:600;font-size:13px} .opt .x{font-size:12px;color:var(--mute)}

/* badges */
.badge{display:inline-flex;align-items:center;gap:5px;padding:2px 9px;border-radius:999px;font-size:11px;font-weight:650;
  background:var(--card2);color:var(--mute);border:1px solid var(--line);white-space:nowrap}
.badge.ok{color:var(--ok);background:color-mix(in srgb,var(--ok) 13%,transparent);border-color:transparent}
.badge.warn{color:var(--warn);background:color-mix(in srgb,var(--warn) 14%,transparent);border-color:transparent}
.badge.bad{color:var(--bad);background:color-mix(in srgb,var(--bad) 13%,transparent);border-color:transparent}
.badge.acc{color:var(--accent-ink);background:var(--accent);border-color:transparent}
.badge.blue{color:var(--series);background:var(--series-soft);border-color:transparent}

/* lists */
.list{display:flex;flex-direction:column}
.item{display:flex;align-items:center;gap:12px;padding:10px 4px;border-top:1px solid var(--line);min-width:0}
.item:first-child{border-top:0}
.item .t{flex:1;min-width:0}
.item .t b{display:block;font-weight:600;font-size:13px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.item .t small{display:block;color:var(--mute);font-size:11.5px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.item .end{display:flex;align-items:center;gap:8px;flex:none}
.item.loc .t small,.item.inbox .t small{white-space:normal}
.item.inbox{align-items:flex-start}
.item.inbox .t b>.badge{display:inline-flex;width:auto;margin:0 0 0 8px;vertical-align:2px;font-size:10.5px}
.item .t b.inline{display:inline;font-size:inherit;white-space:normal}
.item small .bad{color:var(--bad)}
.lf-note{font-size:12px;color:var(--mute);margin-top:10px} .lf-note:first-child{margin-top:2px}
.lf-label{font-size:12px;color:var(--mute)}
.loc-tags{display:flex;align-items:center;gap:6px;cursor:pointer;margin-right:4px}
.kind-list{margin:0 0 6px;padding-left:16px;border-left:2px solid var(--line2)}
.link-btn{all:unset;cursor:pointer;align-self:flex-start;color:var(--accent);font-size:12px;font-weight:600;margin-top:4px}
.link-btn:hover{text-decoration:underline;text-underline-offset:3px} .link-btn:focus-visible{outline:2px solid var(--accent);outline-offset:2px;border-radius:4px}
.inbox-h{font-size:11px;font-weight:650;letter-spacing:.04em;text-transform:uppercase;color:var(--mute);margin:14px 0 2px}
.inbox-h:first-child{margin-top:2px}
button.busy{opacity:.55;pointer-events:none}
.thumb{width:34px;height:34px;border-radius:9px;display:grid;place-items:center;flex:none;background:var(--card2);color:var(--mute)}
.thumb svg{width:16px;height:16px}
.thumb.in{color:var(--violet);background:color-mix(in srgb,var(--violet) 14%,transparent)}
.thumb.out{color:var(--blue);background:color-mix(in srgb,var(--blue) 14%,transparent)}
.thumb.ok{color:var(--ok);background:color-mix(in srgb,var(--ok) 14%,transparent)}
.thumb.warn{color:var(--warn);background:color-mix(in srgb,var(--warn) 14%,transparent)}
.thumb.bad{color:var(--bad);background:color-mix(in srgb,var(--bad) 13%,transparent)}
.empty{color:var(--mute);font-size:13px;padding:22px 12px;text-align:center}
.empty b{display:block;color:var(--ink);font-size:14px;margin-bottom:4px}
.empty svg{width:30px;height:30px;margin:0 auto 10px;opacity:.6}
.notice{display:flex;gap:10px;align-items:flex-start;padding:11px 13px;border-radius:12px;font-size:12.5px;
  background:var(--card2);border:1px solid var(--line)}
.notice svg{width:16px;height:16px;flex:none;margin-top:1px}
.notice.warn{background:color-mix(in srgb,var(--warn) 10%,transparent);border-color:color-mix(in srgb,var(--warn) 25%,transparent)}
.notice.warn svg{color:var(--warn)}
.notice.bad{background:color-mix(in srgb,var(--bad) 9%,transparent);border-color:color-mix(in srgb,var(--bad) 25%,transparent)}
.notice.bad svg{color:var(--bad)}
.notice.acc{background:var(--accent-soft);border-color:color-mix(in srgb,var(--accent) 30%,transparent)}
.notice.acc svg{color:var(--accent)}
.notice .grow b{display:block}
.kv{display:grid;grid-template-columns:auto 1fr;gap:6px 16px;font-size:12.5px}
.kv dt{color:var(--mute)} .kv dd{margin:0;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}

/* log */
.log{max-height:300px;overflow:auto;font:12px/1.6 ui-monospace,SFMono-Regular,Menlo,monospace}
.log div{display:flex;gap:12px;white-space:pre-wrap;word-break:break-word;padding:1px 0}
.log time{color:var(--faint);flex:none}
.log div.bad{color:var(--bad)}
pre.reptext{margin:8px 0;max-height:340px;overflow:auto;background:var(--card2);border-radius:10px;padding:10px 12px;
  font:11.5px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;white-space:pre-wrap;word-break:break-word}

/* drop zone */
.drop{border:1.5px dashed var(--line2);border-radius:14px;padding:26px 16px;text-align:center;color:var(--mute);cursor:pointer;transition:.15s}
.drop b{color:var(--ink)}
.drop:hover{border-color:var(--mute);background:var(--card2)}
.drop svg{width:28px;height:28px;margin:0 auto 8px;opacity:.8}
body.dragging .drop{border-color:var(--accent);background:var(--accent-soft);color:var(--ink)}
.veil{position:fixed;inset:14px;border:2px dashed var(--accent);border-radius:22px;background:color-mix(in srgb,var(--bg) 72%,transparent);
  display:none;place-items:center;z-index:50;font-size:17px;font-weight:650;pointer-events:none;text-align:center;padding:20px;backdrop-filter:blur(4px)}
body.dragging .veil{display:grid}

/* update pipeline */
.pipe{display:grid;grid-template-columns:1fr auto 1fr;gap:12px;align-items:center;margin:4px 0 14px}
.pipe .end{background:var(--card2);border-radius:12px;padding:10px 12px;min-width:0}
.pipe .end .l{font-size:11px;color:var(--mute);text-transform:uppercase;letter-spacing:.05em;font-weight:650}
.pipe .end .v{font-size:17px;font-weight:650;letter-spacing:-.01em}
.pipe .arrow svg{width:20px;height:20px;color:var(--faint)}
.steps{display:flex;align-items:center;margin:4px 0 10px}
.step{display:flex;align-items:center;gap:6px;font-size:11.5px;color:var(--faint);white-space:nowrap}
.step i{width:20px;height:20px;border-radius:50%;border:1.5px solid var(--line2);display:grid;place-items:center;font-style:normal;font-size:10px;font-weight:700}
.step.done{color:var(--mute)} .step.done i{background:var(--ok);border-color:var(--ok);color:#fff}
.step.now{color:var(--ink);font-weight:650} .step.now i{border-color:var(--accent);box-shadow:0 0 0 3px var(--accent-soft)}
.step.fail{color:var(--bad)} .step.fail i{border-color:var(--bad);color:var(--bad)}
.link{flex:1;height:1.5px;background:var(--line2);margin:0 8px;min-width:10px}
.timeline .item .thumb{width:30px;height:30px}

/* services */
.svcs{display:grid;grid-template-columns:repeat(auto-fill,minmax(270px,1fr));gap:10px}
.svc{background:var(--card2);border-radius:12px;padding:12px;display:flex;gap:12px;align-items:flex-start;border:1px solid var(--line);cursor:pointer}
.svc .d{flex:1;min-width:0}
.svc .t{font-weight:600;font-size:13px}
.svc .x{font-size:11.5px;color:var(--mute);margin-top:2px}
.svc .s{font-size:11.5px;margin-top:6px;display:flex;align-items:center;gap:6px;color:var(--mute)}
.svc .s .dot{width:6px;height:6px;animation:none;box-shadow:none}
.svc .s.on .dot{background:var(--ok)} .svc .s.busy .dot{background:var(--accent)} .svc .s.on,.svc .s.busy{color:var(--ink)}
.svc.dis{opacity:.5}

/* charts */
.chart{position:relative}
.chart svg{width:100%;height:150px;overflow:visible}
.chart .grid line{stroke:var(--line);stroke-width:1}
.chart .axis text{fill:var(--faint);font-size:10px;font-variant-numeric:tabular-nums}
.chart .area{fill:var(--series-soft)}
.chart .line{fill:none;stroke:var(--series);stroke-width:2;stroke-linejoin:round;stroke-linecap:round}
.chart .cross{stroke:var(--mute);stroke-width:1;stroke-dasharray:3 3}
.chart .pt{fill:var(--series);stroke:var(--card);stroke-width:2}
.chart .last text{fill:var(--ink);font-size:11px;font-weight:600}
.tip{position:absolute;pointer-events:none;background:var(--ink);color:var(--bg);font-size:11.5px;font-weight:600;padding:5px 9px;border-radius:8px;
  white-space:nowrap;transform:translate(-50%,-115%);box-shadow:0 6px 18px rgba(0,0,0,.3);z-index:3}
.tip span{font-weight:450;opacity:.75;margin-left:6px}
.chart-empty{height:150px;display:grid;place-items:center;color:var(--faint);font-size:12.5px;border:1px dashed var(--line2);border-radius:12px}
.libtiles{grid-template-columns:repeat(3,minmax(0,1fr));gap:10px}
@media (max-width:620px){.libtiles{grid-template-columns:repeat(2,minmax(0,1fr))}}
.hbars{display:flex;flex-direction:column;gap:7px}
.hbar{display:grid;grid-template-columns:52px 1fr auto;gap:10px;align-items:center;font-size:12px}
.hbar .k{font-weight:600;text-transform:uppercase;font-size:11px;letter-spacing:.03em}
.hbar .track{height:10px;border-radius:0 4px 4px 0;background:transparent}
.hbar .track i{display:block;height:100%;background:var(--series);border-radius:0 4px 4px 0;min-width:2px}
.hbar .n{text-align:right;white-space:nowrap;min-width:92px;color:var(--mute);font-variant-numeric:tabular-nums}

/* playlists */
.pl{display:block}
.pl-head{display:flex;gap:16px;align-items:center;margin-bottom:14px}
.cover.pl-cover{width:112px;height:112px;border-radius:18px;flex:none}
.pl-gone{display:flex;gap:8px;align-items:center;margin-top:3px}
.pl-size{display:flex;gap:6px;align-items:center;margin-top:4px}
.pl-size svg{width:13px;height:13px;flex:none}
.pl-color{position:absolute;right:5px;bottom:5px;width:16px;height:16px;border-radius:50%;border:2px solid rgba(255,255,255,.85);box-shadow:0 1px 3px rgba(0,0,0,.4);cursor:pointer;z-index:1}
.pl-color input{position:absolute;inset:0;opacity:0;cursor:pointer;width:100%;height:100%}
.cover.pl-mini{border-radius:8px}
.pl-name{font-size:22px;font-weight:700;letter-spacing:-.02em;border:1px solid transparent;border-radius:8px;padding:1px 6px;margin-left:-7px;outline:none;min-width:40px}
.pl-name:hover{border-color:var(--line2)} .pl-name:focus{border-color:var(--accent);background:var(--card2)}
.tracks{width:100%;border-collapse:collapse;font-size:12.5px}
.tracks th{font-size:11px;color:var(--mute);font-weight:600;text-align:left;padding:6px 8px;border-bottom:1px solid var(--line);text-transform:uppercase;letter-spacing:.04em}
.tracks td{padding:7px 8px;border-bottom:1px solid var(--line);vertical-align:middle}
.tracks tr:last-child td{border-bottom:0}
.tracks td.i{width:34px;color:var(--faint);font-variant-numeric:tabular-nums;text-align:right}
.tracks td.d{width:56px;color:var(--mute);font-variant-numeric:tabular-nums;text-align:right}
.tracks td.f{width:56px}
.tracks td.x{width:40px;text-align:right}
.tracks td b{font-weight:600;display:block}
.tracks td small{color:var(--mute);font-size:11.5px}
.tracks td .ell{max-width:340px} .tracks td small.ell{display:block}
.tracks tr.drag{opacity:.35}
.tracks tr.over td{box-shadow:inset 0 2px 0 var(--accent)}
.tracks tr.waiting td{background:var(--accent-soft)}
.tracks tr.missing{opacity:.5}
.tracks tr:hover td.x button{opacity:1}
.tracks td.x button{opacity:.35}
.handle{cursor:grab;color:var(--faint)}
.fmt{font-size:10px;font-weight:700;padding:2px 6px;border-radius:5px;background:var(--card3);color:var(--mute);letter-spacing:.03em;text-transform:uppercase}
.add{margin-top:16px;padding-top:14px;border-top:1px solid var(--line)}
.add-row{display:flex;gap:10px;align-items:center}
.add-row input{flex:1;min-width:0}
.wiz-kinds{display:grid;grid-template-columns:1fr 1fr;gap:8px}
.wiz-kind{display:flex;gap:10px;align-items:center;text-align:left;padding:11px 12px;border-radius:12px;border:1px solid var(--line);background:var(--card2);white-space:normal}
.wiz-kind:hover{border-color:var(--line2)}
.wiz-kind.on{border-color:var(--accent);background:var(--accent-soft)}
.wiz-kind b{display:block;font-size:13px;font-weight:650;color:var(--ink)}
.wiz-ico{width:30px;height:30px;border-radius:9px;display:grid;place-items:center;background:var(--accent-soft);color:var(--accent);flex:none}
.wiz-ico svg{width:16px;height:16px}
.results{max-height:300px;overflow:auto;margin-top:8px}
.results .item{padding:7px 4px}


/* ── now playing on the phone (v3) ── */
body.has-mini .content{padding-bottom:140px}
.mini{position:fixed;left:24px;right:24px;bottom:16px;max-width:none;margin:0 auto;z-index:25;display:grid;
  grid-template-columns:minmax(180px,1fr) minmax(300px,1.5fr) minmax(max-content,1fr);align-items:center;gap:20px;
  padding:10px 16px 10px 10px;border-radius:18px;border:1px solid var(--line2);
  background:var(--card);
  box-shadow:0 18px 44px rgba(0,0,0,.38)}
.mini .who-np{display:flex;align-items:center;gap:12px;min-width:0}
.mini .art-btn{all:unset;cursor:pointer;flex:none;border-radius:10px}
.mini .art-btn:hover .art{box-shadow:0 0 0 2px var(--line2)}
.mini .art-btn:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
.mini .art{width:52px;height:52px;transition:box-shadow .15s;border-radius:10px;background:var(--card3);overflow:hidden;display:grid;place-items:center;color:var(--mute)}
.mini .art img{width:100%;height:100%;object-fit:cover;display:block}
.mini .art svg{width:20px;height:20px}
.mini .meta{min-width:0}
.mini .meta .ttl{all:unset;cursor:pointer;display:block;max-width:100%;font-size:13.5px;font-weight:600;letter-spacing:-.005em}
.mini .meta .ttl:hover{text-decoration:underline;text-underline-offset:3px}
.mini .meta .ttl:focus-visible{outline:2px solid var(--accent);outline-offset:1px;border-radius:4px}
.mini .meta .sub{color:var(--mute);font-size:12px;margin-top:2px}
.mini .meta .sub .lnk{cursor:pointer} .mini .meta .sub .lnk:hover{color:var(--ink);text-decoration:underline;text-underline-offset:3px}
.mini .mid{display:flex;flex-direction:column;align-items:center;gap:2px;min-width:0}
.mini .ctl{display:grid;grid-template-columns:1fr auto auto auto 1fr;align-items:center;gap:8px;width:100%;max-width:620px}
.mini .ctl>#miniMode{grid-column:1;justify-self:end} .mini .ctl>#miniPrev{grid-column:2} .mini .ctl>#miniPlay{grid-column:3}
.mini .ctl>#miniNext{grid-column:4} .mini .ctl>#miniRep{grid-column:5;justify-self:start}
/* Shuffle | Auto-Play: one switch, three states (off, either side). The
   thumb slides under the side that's on; clicking the lit side turns it off. */
.mode-sw{position:relative;display:inline-grid;grid-auto-flow:column;grid-auto-columns:30px;height:26px;padding:2px;border-radius:99px;
  border:1px solid var(--line);background:var(--card);--x:0}
.mode-sw[hidden]{display:none}
.mode-sw button{all:unset;box-sizing:border-box;position:relative;z-index:1;display:grid;place-items:center;height:100%;border-radius:99px;cursor:pointer;color:var(--mute);transition:color .2s}
.mode-sw button:hover{color:var(--ink)}
.mode-sw button:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
.mode-sw button[hidden]{display:none}
.mode-sw button[aria-pressed=true]{color:var(--bg)}
.mode-sw button[aria-disabled=true]{opacity:.45;cursor:default}
.mode-sw svg{width:15px;height:15px}
.mode-thumb{position:absolute;top:2px;left:2px;width:30px;height:calc(100% - 4px);border-radius:99px;background:var(--accent);
  transform:translateX(calc(var(--x) * 30px)) scale(.4);opacity:0;transition:transform .28s cubic-bezier(.2,.8,.2,1),opacity .18s}
.mode-sw[data-on=shuffle] .mode-thumb,.mode-sw[data-on=autoplay] .mode-thumb{transform:translateX(calc(var(--x) * 30px)) scale(1);opacity:1}
.ib{width:34px;height:34px;padding:0;border-radius:50%;display:grid;place-items:center;background:none;border:0;color:var(--ink)}
.ib svg{width:18px;height:18px;fill:currentColor}
.ib:hover{background:var(--card2);filter:none}
.ib.big{width:40px;height:40px;background:var(--ink);color:var(--bg)}
.ib.big svg{width:20px;height:20px}
.ib.big:hover{background:var(--ink);transform:scale(1.05)}
.mini .scrub{display:flex;align-items:center;gap:10px;font-size:11.5px;color:var(--mute);min-width:0;width:100%;max-width:620px}
.mini .scrub .num{min-width:34px;font-variant-numeric:tabular-nums} .mini .scrub .num:first-child{text-align:right}
.mini .bar-wrap{position:relative;flex:1;display:flex;min-width:60px}
.mini .bar-tip{position:absolute;bottom:20px;transform:translateX(-50%);pointer-events:none;background:var(--ink);color:var(--bg);
  font-size:11px;font-weight:600;padding:2px 7px;border-radius:6px;white-space:nowrap;font-variant-numeric:tabular-nums}
/* What a streamed song waits for: a small label on the player's top edge,
   so nothing in it moves when it comes and goes. */
.np-say{position:absolute;left:50%;top:0;transform:translate(-50%,-50%);max-width:calc(100% - 32px);display:flex;align-items:center;gap:8px;
  padding:4px 12px;border-radius:99px;border:1px solid var(--line2);background:var(--card);color:var(--mute);font-size:11.5px;font-weight:550;white-space:nowrap;
  box-shadow:0 4px 14px rgba(0,0,0,.25);animation:fade .2s ease}
.np-say[hidden]{display:none}
.np-say span{overflow:hidden;text-overflow:ellipsis}
.np-say i{width:7px;height:7px;flex:none;border-radius:50%;background:var(--accent);animation:sayPulse 1.2s ease-in-out infinite alternate}
.np-say.bad{color:var(--ink)} .np-say.bad i{background:var(--warn)}
.np-say button{all:unset;cursor:pointer;color:var(--accent);font-weight:650}
.np-say button[hidden]{display:none}
.np-say button:hover{text-decoration:underline;text-underline-offset:3px}
.np-say button:focus-visible{outline:2px solid var(--accent);outline-offset:3px;border-radius:4px}
.np-say button:disabled{opacity:.5;cursor:default}
@keyframes sayPulse{from{opacity:.35}}
/* The seek bar is drawn, not a native range: WebKit doesn't carry a custom
   property into a range's track, so its played part never showed. Fill,
   hover ghost and knob move by transform only (no layout per frame). */
.seek{position:relative;flex:1;min-width:60px;height:18px;display:flex;align-items:center;cursor:pointer;touch-action:none;outline:none;--f:0}
.seek-track{position:relative;flex:1;height:4px;border-radius:99px;overflow:hidden;
  background:color-mix(in srgb,var(--ink) 14%,transparent);transition:height .15s ease}
.seek-track i{position:absolute;inset:0;transform-origin:0 50%;transform:scaleX(0);border-radius:inherit}
.seek-got{background:color-mix(in srgb,var(--ink) 20%,transparent);transition:transform .6s ease}
.seek-ghost{background:color-mix(in srgb,var(--ink) 16%,transparent);opacity:0;transition:opacity .15s}
.seek-fill{background:linear-gradient(90deg,color-mix(in srgb,var(--ink) 70%,transparent),var(--ink))}
.seek-knob{position:absolute;left:0;top:50%;width:13px;height:13px;margin:-6.5px 0 0 -6.5px;border-radius:50%;background:var(--ink);
  box-shadow:0 1px 4px rgba(0,0,0,.35),0 0 0 4px color-mix(in srgb,var(--accent) 0%,transparent);
  transform:translateX(0) scale(0);transition:transform .15s ease,box-shadow .15s ease;pointer-events:none}
.seek:hover .seek-track,.seek.drag .seek-track,.seek:focus-visible .seek-track{height:6px}
.seek:hover .seek-ghost{opacity:1}
.seek:hover .seek-fill,.seek.drag .seek-fill,.seek:focus-visible .seek-fill{background:linear-gradient(90deg,color-mix(in srgb,var(--accent) 70%,transparent),var(--accent))}
.seek.drag .seek-knob{box-shadow:0 1px 4px rgba(0,0,0,.35),0 0 0 5px var(--accent-soft)}
.seek:focus-visible{outline:2px solid var(--accent);outline-offset:3px;border-radius:6px}
@media (prefers-reduced-motion:reduce){.seek-track,.seek-knob,.seek-ghost,.seek-got{transition:none}.np-say i{animation:none}}
.mini.paused .art{opacity:.75}
.mini .tail .more{width:34px;height:34px;border-radius:50%}
@media (max-width:1100px){
  body.has-mini .content{padding-bottom:150px}
  .mini{grid-template-columns:minmax(0,1fr) auto;row-gap:4px;column-gap:14px}
  .mini .mid{grid-column:1/-1;grid-row:2;flex-direction:row;gap:12px}
  .mini .scrub{max-width:none}
  .mini .tail{grid-row:1;grid-column:2}
  body.has-mini :is(.selbar,.save-for){bottom:142px}
}
@media (max-width:860px){
  .mini{left:12px;right:12px;bottom:12px}
  .lab-btn .dev-name{display:none}
}
.mini .tail{display:flex;align-items:center;gap:10px;justify-content:flex-end}
.mini .tail .ib svg{width:17px;height:17px}
.mini .tail .ib[aria-pressed=true]{color:var(--accent);background:var(--accent-soft)}
/* Lyrics, sound, the quality and where it plays. */
.lab-btn{all:unset;box-sizing:border-box;cursor:pointer;display:inline-flex;flex-direction:column;align-items:center;justify-content:center;gap:1px;
  min-width:36px;height:34px;padding:0 7px;border-radius:10px;color:var(--mute);transition:background .15s,color .15s}
.lab-btn svg{width:18px;height:18px;flex:none}
.lab-btn:hover,.lab-btn[aria-expanded=true]{background:var(--card2);color:var(--ink)}
.lab-btn:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
.lab-btn[aria-pressed=true]{color:var(--accent)}
.lab-btn[hidden]{display:none}
/* The quality button while a streamed song gets ready (paintMaking). */
#miniQual,#miniOn{position:relative;overflow:hidden;isolation:isolate}
#miniQual{min-width:70px}
#miniOn{max-width:140px}
@media (max-width:860px){#miniOn{width:auto}}
#miniQual::before,#miniOn::before{content:"";position:absolute;inset:0 -12px 0 0;z-index:-1;opacity:0;transform:translateX(-101%);
  background:linear-gradient(90deg,color-mix(in srgb,var(--accent) 12%,transparent),color-mix(in srgb,var(--accent) 38%,transparent) calc(100% - 12px),transparent)}
#miniQual .q-type{height:18px;line-height:18px;font-size:12px;font-weight:650;letter-spacing:.01em;color:var(--ink);white-space:nowrap;font-variant-numeric:tabular-nums}
#miniQual.making{color:var(--ink)}
#miniQual.making::before{opacity:1;animation:qualIn .7s cubic-bezier(.2,.8,.2,1) both,qualRest 1.1s .7s ease-in-out infinite alternate}
#miniQual.made::before{animation:qualOut .9s ease-in-out both}
#miniQual.made .q-type{-webkit-mask:linear-gradient(90deg,#000 45%,transparent 55%) 0 0/220% 100% no-repeat;mask:linear-gradient(90deg,#000 45%,transparent 55%) 0 0/220% 100% no-repeat;animation:qualName .42s ease-in-out both}
#miniQual.arrives:not(.made)::before{opacity:1;inset:0 auto 0 0;width:var(--got,0%);transform:none;background:color-mix(in srgb,var(--ink) 17%,transparent);transition:width .4s linear}
#miniQual.waits:not(.made)::before,#miniOn.waits::before{opacity:1;inset:0 30% 0 0;background:linear-gradient(90deg,transparent,color-mix(in srgb,var(--ink) 18%,transparent),transparent);animation:qualLight 1.6s linear infinite}
@keyframes qualIn{from{transform:translateX(-101%)}to{transform:translateX(-40%)}}
@keyframes qualRest{from{transform:translateX(-40%)}to{transform:translateX(-60%)}}
@keyframes qualOut{from{opacity:1;transform:translateX(-50%)}47%{opacity:1;transform:none}to{opacity:0;transform:none}}
@keyframes qualName{from{-webkit-mask-position:72% 0;mask-position:72% 0}to{-webkit-mask-position:0 0;mask-position:0 0}}
@keyframes qualLight{from{transform:translateX(-101%)}to{transform:translateX(145%)}}
@media (prefers-reduced-motion:reduce){#miniQual::before,#miniOn::before,#miniQual .q-type{animation:none!important}#miniQual.making::before{transform:translateX(-50%)}#miniQual.waits::before,#miniOn.waits::before{transform:none}}
.lab-btn .dev-row{display:inline-flex;align-items:center;gap:6px;height:18px;flex:none}
.lab-btn .dev-row svg{width:16px;height:16px;color:var(--accent)}
.lab-btn .dev-name{max-width:90px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;line-height:18px;font-size:12px;font-weight:650;color:var(--ink)}
/* The music moved: the new device comes in from the side. */
.lab-btn .dev-row.new{animation:placeIn .32s cubic-bezier(.2,.8,.2,1)}
#miniOn.waits .dev-row{opacity:.7}
@keyframes placeIn{from{opacity:0;transform:translateX(10px)}}
@media (prefers-reduced-motion:reduce){.lab-btn .dev-row.new{animation:none}}
.mini .tail-sep{width:1px;height:22px;background:var(--line2);margin:0 2px}
/* Up next: the queue's one door, with how much is in it. */
.q-btn{display:inline-flex;align-items:center;gap:6px;width:34px;height:34px;padding:0;justify-content:center;border-radius:10px;border:0;
  background:none;color:var(--mute);cursor:pointer;
  transition:background .15s,color .15s}
.q-btn svg{width:17px;height:16px;fill:currentColor}
.q-btn:hover{background:var(--card2);color:var(--ink);filter:none}
.q-btn[aria-pressed=true]{color:var(--accent);background:var(--accent-soft)}
.q-btn:focus-visible{outline:2px solid var(--accent);outline-offset:2px}

/* ⋯ menus */
button.more svg{stroke-width:3.2}
button.more[aria-expanded=true]{color:var(--ink);background:var(--card2);opacity:1!important}
.menu-pop{position:fixed;z-index:70;min-width:200px;max-width:300px;padding:5px;border-radius:12px;background:var(--card);
  border:1px solid var(--line2);box-shadow:0 16px 40px rgba(0,0,0,.35),0 2px 6px rgba(0,0,0,.15);animation:pop .16s cubic-bezier(.2,.8,.2,1)}
.menu-pop.sub{z-index:71;min-width:190px;max-width:290px}
@keyframes pop{from{opacity:0;transform:translateY(-4px) scale(.97)}}
.menu-pop .mi{display:flex;align-items:center;gap:10px;width:100%;padding:7px 10px;border:0;border-radius:8px;background:none;
  color:var(--ink);font-weight:550;font-size:13px;text-align:left}
.menu-pop .mi svg,.menu-pop .mi i{width:15px;height:15px;flex:none;color:var(--mute)}
.menu-pop .mi .sub-chev{width:13px;height:13px;margin-left:auto;transform:rotate(-90deg);opacity:.6}
.menu-pop .mi.has-sub[aria-expanded=true]{background:var(--card2)}
.menu-pop .mi:hover:not(:disabled),.menu-pop .mi:focus-visible{background:var(--card2);filter:none;outline:none}
.menu-pop .mi.danger,.menu-pop .mi.danger svg{color:var(--bad)}
.menu-pop .sep{height:1px;margin:5px 6px;background:var(--line)}
.menu-pop .head{display:flex;flex-direction:column;gap:1px;padding:8px 10px 9px;margin-bottom:4px;border-bottom:1px solid var(--line)}
.menu-pop .head small{font-size:10px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:var(--faint)}
.menu-pop .head b{font-size:13.5px;font-weight:650}
.menu-pop .head span{font-size:11.5px;color:var(--mute)}
.menu-pop .head span:empty{display:none}
.menu-pop .mi.two>svg:last-child:not(:first-child){margin-left:auto;color:var(--accent)}
.menu-pop .mi.two.on>svg:first-child{color:var(--accent)}
.menu-pop .note{padding:6px 10px 4px;font-size:11.5px;color:var(--mute);line-height:1.4}

/* Choices side by side: the player's quality and Plays on. */
.menu-pop .fcard{padding:2px 6px 4px}
.menu-pop .fcard .seg{align-self:stretch}
.menu-pop .fcard .seg button{flex:1;padding:7px 6px;text-align:center;justify-content:center}
.menu-pop .fc-more .seg{flex:1}
.menu-pop:has(.tiles,.fcard){width:340px;max-width:calc(100vw - 16px);padding:8px}
.menu-pop:has(.tiles,.fcard) .head{border:0;margin:0;padding:4px 6px 8px}
.menu-pop:has(.tiles,.fcard) .note{padding:7px 6px 3px}
.menu-pop .tiles{display:grid;grid-auto-flow:column;grid-auto-columns:minmax(96px,1fr);gap:6px;overflow-x:auto}
.menu-pop .tiles.compact{grid-auto-columns:minmax(148px,1fr)}
.menu-pop .mtile{position:relative;flex-direction:column;justify-content:flex-start;gap:5px;min-width:0;padding:11px 6px 9px;border-radius:10px;
  border:1.5px solid transparent;background:var(--card2);text-align:center;transition:background .15s,border-color .15s}
.menu-pop .mtile>svg:first-child{width:22px;height:22px;color:var(--ink);opacity:.82}
.menu-pop .mtile>span{min-width:0;max-width:100%}
.menu-pop .mtile b{display:block;font-size:12.5px;font-weight:650;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.menu-pop .mtile.mi small{max-width:none;font-weight:450;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden;white-space:pre-line;font-size:11px;line-height:1.3;color:var(--mute)}
.menu-pop .mtile:hover:not(:disabled),.menu-pop .mtile:focus-visible{background:var(--card3)}
.menu-pop .mtile:focus-visible{border-color:var(--ink)}
.menu-pop .mtile.on,.menu-pop .mtile.on:hover{background:var(--accent-soft);border-color:var(--accent)}
.menu-pop .mtile.on>svg:first-child{color:var(--accent);opacity:1}
.menu-pop .mtile>svg:last-child:not(:first-child){position:absolute;top:6px;right:6px;width:12px;height:12px;stroke-width:3;color:var(--accent)}
.menu-pop .compact .mtile{flex-direction:row;align-items:center;gap:9px;padding:8px 10px;text-align:left}
.menu-pop .compact .mtile>svg:first-child{width:19px;height:19px}

/* the phone's queue (v3 step 4) */
.qd{position:fixed;top:0;right:0;bottom:0;z-index:40;width:min(400px,94vw);display:flex;flex-direction:column;
  background:var(--card);border-left:1px solid var(--line2);
  transform:translateX(104%);visibility:hidden;transition:transform .22s cubic-bezier(.2,.8,.2,1),visibility 0s .22s}
.qd.open{transform:none;visibility:visible;box-shadow:-24px 0 60px rgba(0,0,0,.35);transition:transform .22s cubic-bezier(.2,.8,.2,1)}
.qd-head{display:flex;align-items:center;gap:6px;padding:18px 14px 12px 20px;border-bottom:1px solid var(--line)}
.qd-head h2{margin:0;font-size:17px;letter-spacing:-.01em}
.qd-list{flex:1;overflow:auto;padding:6px 8px 24px}
.qd-list .notice{margin:8px 4px}
.qd-label{font-size:11px;font-weight:650;color:var(--mute);text-transform:uppercase;letter-spacing:.06em;padding:14px 12px 6px}
.qrow{display:grid;grid-template-columns:26px minmax(0,1fr) auto 30px;align-items:center;gap:10px;padding:6px 4px 6px 8px;border-radius:10px;min-width:0}
.qrow:hover{background:var(--card2)}
.qrow .qi{color:var(--faint);font-size:12px;text-align:right;font-variant-numeric:tabular-nums}
.qrow .qi svg{width:16px;height:16px;color:var(--accent);display:block;margin-left:auto}
.qrow .t{min-width:0}
.qrow .t b{display:block;font-size:13px;font-weight:600}
.qrow .t small{display:block;font-size:11.5px;color:var(--mute)}
.qrow.now{background:var(--accent-soft)}
.qrow .qd-dur{font-size:11.5px;color:var(--mute);font-variant-numeric:tabular-nums}
.qrow button.more{opacity:0}
.qrow:hover button.more,.qrow button.more:focus-visible{opacity:1}
.qrow[draggable=true]{cursor:grab}
.qrow.drag{opacity:.35}
.qrow.over-up{box-shadow:inset 0 2px 0 var(--accent)}
.qrow.over-down{box-shadow:inset 0 -2px 0 var(--accent)}
.qd-rows .qd-label:first-child{padding-top:10px}

/* Devices & Sync (5.3): rows that open in place, as on the phone */
.fr,.fr-row{border-top:1px solid var(--line)}
.fr.flash{background:color-mix(in srgb,var(--accent) 14%,transparent);border-radius:10px}
.fr{scroll-margin-top:calc(var(--top) + 20px);transition:background .4s}
.fr>summary,.fr-row{list-style:none;display:flex;align-items:center;gap:14px;padding:12px 4px;min-width:0}
.fr>summary{cursor:pointer;border-radius:10px}
.fr>summary::-webkit-details-marker{display:none}
.fr>summary:hover{background:var(--card2)}
.fr>summary .t,.fr-row .t{flex:1;min-width:0}
.fr b,.fr-row b{display:block;font-weight:600;font-size:14px}
.fr small,.fr-row small{display:block;font-size:12.5px;color:var(--mute);margin-top:1px}
.fr>summary::after{content:'';flex:none;width:7px;height:7px;border-right:2px solid var(--mute);border-bottom:2px solid var(--mute);transform:rotate(-45deg);transition:transform .2s;margin:0 8px 0 2px}
.fr[open]>summary::after{transform:rotate(45deg);border-color:var(--accent)}
.fr-body{padding:0 4px 12px 52px}
.fr[open]:not(.was-open)>.fr-body{animation:fold .22s cubic-bezier(.2,.8,.2,1)}
.fr-body>.opt:first-child{border-top:0}
.fr .thumb,.fr-row .thumb{width:38px;height:38px;border-radius:11px}
.thumb.acc{color:var(--accent);background:var(--accent-soft)}
.dv{position:relative;width:38px;height:38px;border-radius:12px;display:grid;place-items:center;flex:none;--dv:var(--mute);color:var(--dv);background:linear-gradient(135deg,color-mix(in srgb,var(--dv) 30%,transparent),color-mix(in srgb,var(--dv) 12%,transparent));transition:color .3s,background .3s}
.dv svg{width:20px;height:20px}
.dv.on{--dv:var(--ok)} .dv.lost{--dv:var(--bad)} .dv.trouble{--dv:var(--warn)}
.dv-m{position:absolute;right:-4px;bottom:-4px;width:17px;height:17px;border-radius:50%;display:grid;place-items:center;background:var(--dv);color:#fff;border:2px solid var(--card);font-size:10px;font-weight:800;line-height:1}
.dv-m svg{width:9px;height:9px;stroke-width:4}
.add-two{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:28px;padding-top:4px}
.add-two h3{margin:0 0 8px;font-size:13.5px}
/* Each disk with music: what is on it, and its room. */
.place-off{font-size:12.5px;color:var(--warn)} .thumb.acc.off{color:var(--warn);background:color-mix(in srgb,var(--warn) 14%,transparent)}
/* This device: its drives, and under each what it holds. */
.dr-sum{padding:14px 0 12px} .dr-sum .x{font-size:12.5px;color:var(--mute);margin-top:6px}
.dr-sum-t{display:flex;align-items:baseline;gap:6px;font-size:13.5px;color:var(--mute)} .dr-sum-t b{font-size:22px;font-weight:700;letter-spacing:-.02em;color:var(--ink)} .dr-sum-t span{margin-left:auto}
.dr-coming{font-size:12.5px;color:var(--accent);padding:0 0 12px}
.drive>summary .end{font-variant-numeric:tabular-nums}
.set-sect .drive>.fr-body{padding-left:60px;position:relative}
.set-sect .drive>.fr-body>:is(.opt,.fr){margin-left:0} .set-sect .drive>.fr-body>:is(.opt,.fr)::before{left:0}
.set-sect .drive>.fr-body>.opt,.set-sect .drive .fr>summary{padding-left:0;min-height:48px}
.set-sect .drive .fr>.fr-body{padding:0 16px 14px 0;background:none;box-shadow:none}
.set-sect .drive .fr .fr-body>.opt{margin:0;padding-left:0;padding-right:0} .set-sect .drive .fr .fr-body>.opt::before{left:0}
.set-sect .drive .fr[open]>summary{background:none}
.set-sect .drive .fr>summary .end{max-width:60%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:color-mix(in srgb,var(--accent) 62%,var(--ink));font-weight:550}
.drive .opt .x{white-space:pre-line}
.dr-say{font-size:12.5px;color:var(--mute);padding:10px 16px 8px 0}
.dr-note,.dr-size{font-size:12.5px;color:var(--mute);line-height:1.45} .dr-note{padding:2px 0 8px} .dr-size:empty{display:none} .dr-size.bad{color:var(--bad)}
.dr-mode{padding:4px 16px 0 0} .dr-mode .seg{display:flex;max-width:360px} .dr-mode .seg button{flex:1;text-align:center;justify-content:center} .dr-mode .dr-say{padding:9px 0 10px} .set-sect .drive .dr-mode .seg.slid::before{display:block}
.dr-side{display:grid;grid-template-rows:0fr;opacity:0;visibility:hidden;transition:grid-template-rows .26s cubic-bezier(.215,.61,.355,1),opacity .2s,visibility 0s .26s}
.dr-side>div{min-height:0;overflow:hidden} .set-sect .drive .dr-side .fr,.set-sect .drive .dr-side .opt{margin-left:0;margin-right:0} .dr-side{margin-right:-16px} .set-sect .drive .dr-side .opt{padding-left:0} .set-sect .drive .dr-side .fr .opt{padding-right:0} .set-sect .drive .dr-side :is(.opt,.fr)::before{left:0} .dr-side.on{grid-template-rows:1fr;opacity:1;visibility:visible;transition:grid-template-rows .26s cubic-bezier(.215,.61,.355,1),opacity .26s}
.dr-under{margin:0 16px 8px 2px;padding-left:16px;border-left:2px solid color-mix(in srgb,var(--accent) 45%,transparent)}
.dr-start .x:empty,.dr-start .x.bad:empty{display:none} .dr-start .x.bad{color:var(--bad)}
.dr-tool>.dr-look{min-width:0;max-width:100%;overflow:hidden;font-size:13px}
.dr-look:empty{display:none} .dr-look .x{font-size:12.5px;color:var(--mute)} .dr-look .bar{margin:4px 0 6px}
.dr-look-top{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;padding:4px 0 8px}
.dr-far{display:flex;align-items:center;justify-content:space-between;gap:12px;font-variant-numeric:tabular-nums}
.dr-songs{min-height:172px} .dr-song{display:flex;gap:10px;align-items:flex-start;padding:5px 0} .dr-song>.dot{width:9px;height:9px;margin:5px 2px 0;flex:none;box-shadow:none;animation:none} .dr-song>div{min-width:0}
.dr-marks{display:flex;flex-wrap:wrap;gap:0 14px;font-size:12px;color:var(--mute)} .dr-marks .ok{color:var(--ok)}
.dr-song.new{animation:dr-in .26s cubic-bezier(.215,.61,.355,1)} @keyframes dr-in{from{opacity:0;transform:translateY(-8px)}}
.dr-named{padding:6px 0 4px;line-height:1.55} .dr-ends{display:flex;justify-content:space-between;gap:10px;flex-wrap:wrap;margin-top:10px}
.dr-find{border-top:1px solid var(--line);min-width:0} .dr-find:first-of-type{margin-top:4px}
.dr-find>summary{display:flex;align-items:center;gap:10px;min-height:46px;padding:6px 2px;cursor:pointer;list-style:none} .dr-find>summary::-webkit-details-marker{display:none} .dr-find>summary>div{flex:1;min-width:0} .dr-find>summary b{display:block;font-size:13.5px;font-weight:600;color:var(--ink)} .dr-find>summary .x{font-size:12px;color:var(--mute);margin-top:1px}
.dr-find>summary::after{content:'';flex:none;width:6px;height:6px;border-right:2px solid var(--mute);border-bottom:2px solid var(--mute);transform:rotate(-45deg);transition:transform .2s;margin:0 4px 0 2px}
.dr-find[open]>summary::after{transform:rotate(45deg);border-color:var(--accent)}
.dr-sel-bar{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;padding:6px 8px;border-radius:9px;background:var(--card2);margin:4px 0 6px;font-size:12px;color:var(--mute)}
.dr-sel-bar label{display:inline-flex;align-items:center;gap:7px;cursor:pointer;color:var(--ink);font-weight:550}
.dr-pick-list{max-height:260px;overflow-y:auto;overflow-x:hidden;border:1px solid var(--line);border-radius:10px;background:var(--card);min-width:0;max-width:100%}
.dr-pick-row{display:flex;align-items:center;flex-wrap:wrap;gap:6px 9px;padding:7px 10px;border-top:1px solid var(--line);cursor:pointer;font-size:12.5px;min-width:0}
.dr-pick-row:first-child{border-top:0}
.dr-pick-row:hover{background:color-mix(in srgb,var(--ink) 4%,transparent)}
.dr-pick-row input[type=checkbox]{flex:none;margin:0;accent-color:var(--accent);width:15px;height:15px;cursor:pointer}
.dr-pick-info{flex:1 1 140px;min-width:0}
.dr-pick-info b{display:block;font-weight:550;font-size:12.5px}
.dr-pick-info small{display:block;font-size:11.5px;color:var(--mute)}
.dr-chip{flex:0 1 auto;max-width:100%;overflow:hidden;text-overflow:ellipsis;font-size:11px;font-weight:600;padding:2px 7px;border-radius:99px;background:var(--card2);color:var(--mute);white-space:nowrap}
.dr-chip.warn{color:var(--warn);background:color-mix(in srgb,var(--warn) 14%,transparent)}
.dr-chip.ok{color:var(--ok);background:color-mix(in srgb,var(--ok) 14%,transparent)}
.dr-pick-q{display:flex;align-items:center;gap:2px;flex:none}
.dr-pick-q button{width:26px;height:26px;padding:0;display:inline-grid;place-items:center;color:var(--mute)}
.dr-pick-q button:hover{color:var(--ink)}
.dr-pick-q svg{width:14px;height:14px}
.dr-pick-acts{display:flex;align-items:center;gap:8px;flex-wrap:wrap;padding:8px 0 4px}
.diag-exc-group{padding:10px 0;border-top:1px solid var(--line)} .diag-exc-group:first-child{border-top:0;padding-top:2px}
.diag-exc-head{display:flex;align-items:baseline;justify-content:space-between;gap:10px;flex-wrap:wrap;margin-bottom:6px}
.diag-exc-head b{font-size:13.5px}
@media (prefers-reduced-motion:reduce){.dr-side,.dr-side.on{transition:none} .dr-song.new{animation:none}}
.dr-picks{display:flex;flex-direction:column;margin:0 -10px 6px}
.dr-pick{display:flex;align-items:center;gap:12px;padding:8px 10px;border:0;border-radius:10px;background:none;color:var(--ink);font:inherit;text-align:left;cursor:pointer;white-space:normal}
.dr-pick:hover{background:color-mix(in srgb,var(--ink) 5%,transparent)} .dr-pick:focus-visible{outline:2px solid var(--accent);outline-offset:-2px}
.dr-pick b{display:block;font-size:13.5px;font-weight:550} .dr-pick.on b{font-weight:650} .dr-pick small{display:block;font-size:12px;color:var(--mute)}
.dr-dot{flex:none;width:18px;height:18px;border-radius:50%;border:2px solid var(--card3);box-sizing:border-box;transition:border .18s} .dr-pick.on .dr-dot{border:5px solid var(--accent)}
.dr-plan{display:flex;flex-direction:column;gap:9px;padding:12px 14px;border-radius:12px;background:var(--card2)} .dr-plan .btns{display:flex;gap:8px;margin-top:3px}
.room i.d0,.room-k i.d0{background:var(--accent)} .room i.d1,.room-k i.d1{background:color-mix(in srgb,var(--accent) 48%,var(--card))} .room i.d2,.room-k i.d2{background:color-mix(in srgb,var(--accent) 50%,var(--ink))} .room i.d3,.room-k i.d3{background:color-mix(in srgb,var(--accent) 24%,var(--card))}
.fr .room-k b{display:inline;font-size:12px}
.drive summary>.ac-c{position:static;padding:4px;border:0;background:none;min-height:0}
.set-sect .drive .fr>.fr-body>:first-child{padding-top:0}
.room{display:flex;gap:2px;height:9px;border-radius:99px;background:var(--card3);overflow:hidden;margin:11px 0 8px}
.room>i{display:block;height:100%} .room i.here,.room-k i.here{background:var(--accent)}
.room i.copies,.room-k i.copies{background:color-mix(in srgb,var(--accent) 60%,transparent)}
.room i.kept,.room-k i.kept{background:color-mix(in srgb,var(--accent) 32%,transparent)}
.room i.other,.room-k i.other{background:color-mix(in srgb,var(--mute) 55%,transparent)}
.room-k{display:flex;flex-wrap:wrap;gap:3px 16px;font-size:12px;color:var(--mute)} .room-k b{color:var(--ink);font-weight:600}
.room-k i{display:inline-block;width:8px;height:8px;border-radius:50%;margin-right:6px;background:var(--card3)}
@media (max-width:640px){.fr-body{padding-left:4px} .set-sect .drive>.fr-body{padding-left:26px} .dr-sum-t{flex-wrap:wrap} .dr-sum-t span{margin-left:0;flex-basis:100%}}

/* what was found online: parts that open */
.found-all{display:flex;align-items:center;gap:10px;flex-wrap:wrap;padding:0 4px 10px}
details.found{border-top:1px solid var(--line)}
details.found:first-child{border-top:0}
details.found>summary{list-style:none;cursor:pointer;display:flex;align-items:center;gap:12px;padding:10px 8px 10px 4px}
details.found>summary::-webkit-details-marker{display:none}
details.found>summary:hover{background:var(--card)}
details.found>summary .t{flex:1;min-width:0}
details.found>summary b{display:block;font-weight:600;font-size:13px}
details.found>summary small{display:block;font-size:11.5px}
details.found>summary::after{content:'';flex:none;width:7px;height:7px;border-right:2px solid var(--mute);border-bottom:2px solid var(--mute);transform:rotate(45deg);transition:transform .15s;margin:0 4px 3px}
details.found[open]>summary::after{transform:rotate(-135deg);margin-bottom:-3px}
details.found>.found-rows{padding:0 0 8px 14px}

/* step 5: Advanced disclosure, danger zone */
details.adv{margin-top:16px}
details.adv>summary{list-style:none;cursor:pointer;display:flex;align-items:center;gap:8px;padding:12px 14px;border-radius:12px;
  font-size:13px;border:1px dashed var(--line2);color:var(--ink)}
details.adv>summary::-webkit-details-marker{display:none}
details.adv>summary:hover{background:var(--card)}
details.adv>summary .mute{font-weight:450}
details.adv>summary .chev{width:8px;height:8px;border-right:2px solid var(--mute);border-bottom:2px solid var(--mute);transform:rotate(-45deg);transition:transform .15s;margin:0 4px 0 2px}
details.adv[open]>summary .chev{transform:rotate(45deg)}
details.adv[open]>summary{border-style:solid;border-color:var(--line)}
details.adv>.card:first-of-type{margin-top:12px}
.danger-zone{border-color:color-mix(in srgb,var(--bad) 35%,var(--line))}
.danger-zone h2{color:var(--bad)}
/* ── companion v4: less chrome, more control ── */
/* folds (Activity) open with a short slide */
details.fold>summary{border-style:solid;border-color:var(--line)}
details.fold>summary .mute{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0;max-width:60%}
details.fold>summary button{margin:-4px -6px -4px 0}
details.fold .fold-body{margin-top:10px}
details.fold[open] .fold-body{animation:fold .22s cubic-bezier(.2,.8,.2,1)}
@keyframes fold{from{opacity:0;transform:translateY(-6px)}}
#quiet{animation:fold .22s ease-out}

/* pickers and small forms in a popover */
.menu-pop.for-select{max-height:min(420px,70vh);overflow:auto;border-radius:16px}
.menu-pop.for-select .mi{border-radius:11px}
.lay-h{margin:18px 0 8px;font-size:12px;font-weight:650;color:var(--mute)} .lay-h:first-child{margin-top:0}
.menu-pop.picker{width:300px;max-width:calc(100vw - 16px);padding:6px}
.menu-pop.picker input{margin-bottom:4px}
.menu-pop.picker .scroll{max-height:min(340px,50vh);overflow:auto}
.menu-pop .mi .sw{width:12px;height:12px;border-radius:4px;flex:none}
.menu-pop .mi small{color:var(--faint);font-size:11.5px;font-variant-numeric:tabular-nums;max-width:45%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.menu-pop .mi.on{background:var(--accent-soft)}
.menu-pop .mi.two>span{display:flex;flex-direction:column;min-width:0;text-align:left}
.menu-pop .mi.two small{display:block;max-width:none;color:var(--mute);margin-top:1px;white-space:normal;line-height:1.3}
.np-acts .lab{display:inline-flex;flex-direction:column;align-items:center;gap:1px;min-width:46px;padding:2px 4px}
.np-acts .lab small{font-size:8px;font-weight:700;letter-spacing:.06em;line-height:11px;color:var(--mute);max-width:64px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.np-acts .lab.on svg{color:var(--accent)}
.menu-pop .mi.on span{font-weight:650}
.menu-pop.form{width:300px;padding:14px;display:flex;flex-direction:column;gap:10px}
.sws{display:flex;flex-wrap:wrap;gap:7px}
.sws button{width:22px;height:22px;padding:0;border-radius:7px;border:0;background:var(--c);transition:transform .12s,box-shadow .12s}
.sws button:hover{transform:scale(1.12);filter:none}
.sws button.on{box-shadow:0 0 0 2px var(--card),0 0 0 4px var(--c)}

/* Library */
.lib-bar{display:flex;align-items:center;gap:8px;margin-bottom:12px;flex-wrap:wrap}
.lib-bar input{max-width:340px}
/* Search box: the glass on the left picks where a query goes (4.2.0). */
.sbox{--src:var(--accent);position:relative;display:flex;align-items:center;flex:1;max-width:560px;min-width:240px;background:var(--card2);
  border:1px solid var(--line2);border-radius:11px;transition:border-color .15s,box-shadow .15s}
.sbox:focus-within{border-color:var(--src);box-shadow:0 0 0 3px color-mix(in srgb,var(--src) 22%,transparent)}
.lib-bar .sbox input[type=search]{max-width:none;flex:1;border:0;background:none;box-shadow:none;padding-left:4px}
.sbox-src{display:inline-flex;align-items:center;gap:6px;flex:none;border:0;background:none;margin:3px;padding:5px 7px 5px 8px;
  border-radius:8px;color:var(--mute);font-weight:650;font-size:12.5px}
.sbox-src:hover,.sbox-src[aria-expanded=true]{background:var(--card);color:var(--ink)}
.sbox-src svg{width:16px;height:16px}
.sbox-src .caret{width:9px;height:9px;opacity:.7;stroke-width:3}
.sbox[data-src=soulseek]{--src:var(--search-soulseek)}
.sbox:not([data-src=local]){border-color:color-mix(in srgb,var(--src) 55%,var(--line2))}
.sbox:not([data-src=local]) .sbox-src{color:var(--src);background:color-mix(in srgb,var(--src) 15%,transparent)}
.sbox>kbd{margin-right:10px}
.sbox:focus-within>kbd,.sbox:not([data-src=local])>kbd{opacity:0;pointer-events:none}
.home-search-bar{gap:10px;margin-bottom:18px}
.home-search-bar .sbox{max-width:none;min-width:300px;flex:1 1 460px;min-height:54px;border-radius:15px;background:var(--card);box-shadow:var(--shadow)}
.home-search-bar .sbox input[type=search]{font-size:16px;padding:14px 12px 14px 6px}
.home-search-bar .sbox-src{padding:8px 12px;margin:5px;border-radius:11px;font-size:13.5px}
.home-search-bar .sbox-src svg{width:18px;height:18px}
.home-search-bar>button,.home-search-bar>select{min-height:48px;border-radius:12px}
.slsk-head{display:flex;align-items:center;gap:12px;margin-bottom:14px}
.slsk-head .dot{width:10px;height:10px}
.slsk-head .dot.on{background:var(--ok);box-shadow:none;animation:none}
.slsk-head .dot.warn{background:var(--warn)}
.slsk-main{width:100%;justify-content:center;min-height:42px;margin:0 0 14px}
.slsk-status .dot{width:8px;height:8px}
.slsk-status .dot.on{background:var(--ok);box-shadow:none;animation:none}
.slsk-status .dot.warn{background:var(--warn)}
nav.top-nav .dl-row-btn.active svg{color:var(--accent);opacity:1}
nav.top-nav .dl-row-btn.ok{color:var(--ok)}
nav.top-nav .dl-row-btn.bad{color:var(--warn)}
.dl-row-btn .count{margin-left:2px;font-variant-numeric:tabular-nums}
.search-landing>.recent-chips{margin-top:0}
.search-landing>.sec{margin-top:24px}
.recent-chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:10px}

section[data-page=search]{--search-soulseek:var(--search-soulseek-shared,#9ddabb);
  --search-hi:#98caff;--search-lossless:#a8dd80;--search-lossy:#ffc18d;--search-danger:#ff8f8e}
:root[data-theme=light] section[data-page=search]{
  --search-soulseek:color-mix(in srgb,var(--search-soulseek-shared,#31b685) 57%,black);
  --search-hi:#165d96;--search-lossless:#426518;--search-lossy:#8b450a;--search-danger:#a52626}
@media (prefers-color-scheme:light){:root:not([data-theme=dark]) section[data-page=search]{
  --search-soulseek:color-mix(in srgb,var(--search-soulseek-shared,#31b685) 57%,black);
  --search-hi:#165d96;--search-lossless:#426518;--search-lossy:#8b450a;--search-danger:#a52626}}
#searchViewBar,#searchRefine{flex-wrap:wrap}
#searchFilters .count{margin-left:2px}
#searchSelect{margin-left:auto}
#searchRefine{padding:10px;margin-bottom:10px}
#searchViewBar{padding-block:4px}
#searchViewBar .seg{max-width:100%}
#searchViewBar .seg button{white-space:normal}
#searchProgress{margin-bottom:10px}
.search-banner{padding:0 4px;min-height:28px}
.search-banner .bar{height:2px;margin-bottom:6px}
.search-banner .bar i{background:var(--accent)}
.search-better{padding:4px 10px;margin-bottom:8px;animation:came .3s ease-out}
.search-better svg{width:16px;color:var(--accent)}
#searchBody{padding-bottom:24px}
.search-list.card{padding:0;overflow:hidden}
.search-list>.search-result,.search-list>.search-branch{border-bottom:1px solid var(--line)}
.search-list>.search-result:last-child,.search-list>.search-branch:last-child{border-bottom:0}
.search-result{min-height:68px;padding:8px 12px;display:flex;align-items:center;gap:12px;scroll-margin-top:70px;transition:background-color .15s}
.search-list>.search-result:hover,.search-branch:not(.open)>.search-result:hover{background:color-mix(in srgb,var(--ink) 4%,transparent)}
.search-result.song{min-height:48px;padding-block:4px}
.search-result.song .search-title{font-size:14.5px}
.search-result.song:hover{background:color-mix(in srgb,var(--ink) 5%,transparent);border-radius:10px}
.search-art{position:relative;flex:none;width:52px;height:52px}
.search-art>.cover{width:100%;height:100%;border-radius:8px;transition:transform .2s ease-out}
.search-result:hover .search-art>.cover{transform:scale(1.04)}
.cover.fresh>img{animation:fade .35s ease-out}
.search-art .search-owned{position:absolute;right:-5px;bottom:-5px;width:18px;height:18px;border-radius:50%;display:grid;place-items:center;background:var(--ok);box-shadow:0 0 0 2px var(--card)}
.search-result .search-art .search-owned svg{width:11px;height:11px;stroke-width:3;color:#04130a}
.search-no{flex:none;width:52px;text-align:center;color:var(--mute);font-size:13px;display:grid;place-items:center}
/* Results arrive one after the other; the rows that wait for them breathe in
   steps, which costs a computer without a graphics card little. */
.came{animation:came .34s cubic-bezier(.2,.8,.2,1) backwards;animation-delay:calc(var(--i)*28ms)}
@keyframes came{from{opacity:0;transform:translateY(10px)}}
.search-waiting .search-result{animation:waits 1.6s steps(8) infinite;animation-delay:calc(var(--i)*-180ms)}
.search-waiting .search-result:hover{background:none}
.search-waiting .search-art,.search-waiting i{background:var(--card3);border-radius:8px}
.search-waiting i{display:block;height:11px;border-radius:5px}
.search-waiting i+i{height:9px;margin-top:8px;opacity:.7}
@keyframes waits{0%,100%{opacity:.75}50%{opacity:.3}}
.search-result .search-line{display:block;line-height:1.35}
.search-result .search-title{font-size:15.5px;font-weight:600;line-height:1.3}
.search-result .search-sub{font-size:13px;font-weight:450;line-height:1.35}
.search-branch>.search-result .search-title{white-space:normal;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
.search-local-list .item{min-height:60px;padding:10px 12px}
.search-local-list .item .t{font-size:15.5px;font-weight:600}
.search-local-list .item .s{font-size:13px}
.search-result svg{width:16px;height:16px;flex:none}
.search-branch>.search-result{padding-block:0}
.search-result .search-end{gap:4px;flex-wrap:nowrap;justify-content:flex-end;flex:none}
.search-result .search-end button{padding:4px 6px}
.search-result .search-format{font-size:10px;font-weight:750;min-width:42px;text-align:center;border-radius:6px;padding:2px 5px;
  color:var(--format);background:color-mix(in srgb,var(--format) 12%,var(--card));border:1px solid color-mix(in srgb,var(--format) 35%,var(--line2))}
.search-format.hi{--format:var(--search-hi)} .search-format.lossless{--format:var(--search-lossless)} .search-format.lossy{--format:var(--search-lossy)}
.search-result .search-owned{color:var(--ok)}
.search-result [type=checkbox]{flex:none;accent-color:var(--accent);width:17px;height:17px}
.search-result.selected{background:var(--accent-soft);box-shadow:inset 3px 0 var(--accent)}
.search-result.problem{background:color-mix(in srgb,var(--bad) 10%,var(--card))}
.search-result .problem{color:var(--search-danger)}
.search-result .dot{width:7px;height:7px}
.search-end>.dot{margin:0 6px 0 8px}
.search-result .dot.free{background:var(--ok)} .search-result .dot.queued{background:var(--warn)}
.search-result .search-toggle{display:flex;gap:12px;align-items:center;text-align:left;min-width:0;flex:1;padding:2px 0}
.search-result .search-toggle{color:var(--ink)}
.search-folder-note{padding:8px 12px}
.search-toggle .chevron{transform:rotate(-90deg);transition:transform 220ms ease-out}
.search-toggle[aria-expanded=true] .chevron{transform:none;color:var(--accent)}
.search-result.open{background:transparent}
.search-branch{transition:margin 220ms ease-out,background-color 220ms ease-out,border-color 220ms ease-out}
.search-branch.open{background:color-mix(in srgb,var(--accent) 5%,var(--card2));border-radius:12px;margin:8px 6px;border:1px solid var(--line2)}
.search-children-wrap{display:grid;grid-template-rows:0fr;transition:grid-template-rows 220ms ease-out}
.search-branch.open>.search-children-wrap{grid-template-rows:1fr}
.search-children{overflow:hidden}
.search-sentinel{height:1px}
.search-get{padding:6px 10px 10px;display:flex;justify-content:flex-end}
.search-get button{min-width:0;white-space:normal;text-align:left}
.search-progress-ring{display:grid;place-items:center;width:29px;height:29px;min-width:29px;padding:0!important;border-radius:50%;
  background:radial-gradient(closest-side,var(--card) 80%,transparent 86%),conic-gradient(var(--accent) var(--progress),var(--line2) 0)}
#searchActivity{position:sticky;bottom:16px;z-index:12;margin:12px 0 0 auto;width:fit-content;display:inline-flex;align-items:center;gap:0;padding:2px;border:1px solid var(--line2);border-radius:999px;background:var(--card);box-shadow:0 4px 16px rgba(0,0,0,.22)}
.has-mini #searchActivity{bottom:109px}
#searchSelection:not([hidden]) + #searchActivity{bottom:72px}
.has-mini #searchSelection:not([hidden]) + #searchActivity{bottom:168px}
#searchActivity .cap-half{border-radius:999px;padding:6px 12px;display:inline-flex;align-items:center;gap:6px;font-size:12px;font-weight:650;white-space:nowrap}
#searchActivity .cap-dot{width:8px;height:8px;border-radius:50%;flex:none}
#searchActivity .cap-right-wrap{display:grid;grid-template-columns:0fr;transition:grid-template-columns 280ms ease-out}
#searchActivity .cap-right-wrap.on{grid-template-columns:1fr}
#searchActivity .cap-right-inner{overflow:hidden;display:inline-flex;align-items:center}
#searchActivity .cap-div{width:1px;height:18px;background:var(--line2);flex:none}
#searchActivity .cap-num{font-variant-numeric:tabular-nums;min-width:34px;text-align:left}
#searchActivity .cap-half.bad{color:var(--warn);background:color-mix(in srgb,var(--warn) 12%,transparent)}
#searchActivity .cap-half.ok{color:var(--ok);background:color-mix(in srgb,var(--ok) 12%,transparent)}
#searchActivity .cap-cue,#searchActivity .cap-ico{display:inline-flex;align-items:center}
#searchSelection{max-width:calc(100vw - 24px)}
.search-menu>button{display:flex;width:100%;justify-content:flex-start;text-align:left}
.search-get-options label{display:flex;align-items:center;gap:8px;padding:5px 0}
.search-get-options fieldset{margin:0 0 12px;border:1px solid var(--line2);border-radius:10px}
.search-get-options input{accent-color:var(--accent)}
@media (max-width:560px){.search-result{gap:8px;padding-inline:8px}.search-result .search-toggle{gap:8px}.search-children{padding-left:0}.search-art{width:42px;height:42px}.search-no{width:28px}}
@media (max-width:860px){}
@media (prefers-reduced-motion:reduce){.search-toggle .chevron,.search-branch,.search-children-wrap,.search-art>.cover{transition:none}.came,.search-better,.search-waiting .search-result,.cover.fresh>img{animation:none}}
.src-pop{width:300px;max-width:calc(100vw - 16px)}
.src-pop .mi{align-items:flex-start}
.src-pop .mi span{white-space:normal;overflow:visible;text-overflow:clip;min-width:0}
.src-pop .mi .src-dot{width:10px;height:10px;border-radius:50%;margin:4px 2px 0;flex:none;background:var(--c)}
.src-pop .mi .src-glass{color:var(--mute)}
.src-pop .mi.soon{opacity:.55;cursor:default}
.src-pop .mi b{display:block;font-weight:650}
.src-pop .mi small{display:block;color:var(--mute);font-weight:500;font-size:11.5px;line-height:1.35;margin-top:1px;max-width:none;white-space:normal;overflow:visible}
.src-pop .mi small.bad{color:var(--bad)}
.src-pop .mi small.ok{color:var(--ok)}
.src-pop .mi.on{background:var(--card2)}
.rel-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(140px,1fr));gap:12px}
.rel{display:flex;flex-direction:column;gap:3px;padding:8px;border:1px solid var(--line);border-radius:12px;background:none;color:inherit;text-align:left;cursor:pointer;min-width:0;font:inherit}
.rel:hover{border-color:var(--line2);background:var(--card2)}
.rel img,.rel .ph{width:100%;aspect-ratio:1;border-radius:8px;object-fit:cover;background:var(--card2);display:grid;place-items:center;color:var(--mute);margin-bottom:4px}
.rel .ph svg{width:28px;height:28px}
.rel b,.rel small{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rel b{font-size:12.5px;font-weight:600}
.rel small{font-size:11.5px;color:var(--mute)}
button.chip{cursor:pointer;color:inherit;font-family:inherit}
button.chip:hover{border-color:var(--line2)}
button.chip.on{border-color:var(--accent);color:var(--accent);background:var(--accent-soft)}
.item>input[type=checkbox]{flex:none;margin:0 2px 0 0}
button.pill{border-radius:99px;padding:6px 10px 6px 13px;max-width:240px;font-weight:550;color:var(--mute)}
button.pill:hover{color:var(--ink)}
button.pill.on{color:var(--ink);background:var(--accent-soft);border-color:color-mix(in srgb,var(--accent) 45%,transparent)}
button.pill .chev{width:6px;height:6px;border-right:1.6px solid currentColor;border-bottom:1.6px solid currentColor;transform:rotate(45deg) translate(-2px,-2px);margin:0 4px 0 2px;flex:none}
button.pill .clr{display:grid;place-items:center;width:18px;height:18px;border-radius:50%;margin-right:-4px}
button.pill .clr:hover{background:var(--card3)}
button.pill .clr svg{width:12px;height:12px}
.lib-card{padding:6px 10px}
.tracks.lib{table-layout:fixed;border-collapse:separate;border-spacing:0}
.tracks.lib th:nth-child(3),.tracks.lib th:nth-child(4){width:21%} .tracks.lib th.w{width:118px}
@media (max-width:1100px){.tracks.lib th.f,.tracks.lib td.f{display:none} .tracks.lib th:nth-child(3),.tracks.lib th:nth-child(4){width:17%} .tracks.lib th.w{width:112px} .tracks.lib th.i{width:34px}}
.tracks.lib th.i{width:44px;text-align:right} .tracks.lib th.f{width:64px} .tracks.lib th.n{width:64px;text-align:right}
.tracks.lib th.d{width:64px;text-align:right} .tracks.lib th.x{width:40px}
.tracks.lib td{padding:6px 8px}
.tracks.lib td.n{text-align:right;color:var(--mute)}
.tracks.lib td.w{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.tracks.lib th.wh{width:172px} .tracks.lib td.wh{white-space:nowrap;overflow:hidden}
.where{display:inline-flex;align-items:center;gap:4px;max-width:150px;font-size:11px;line-height:16px;padding:1px 6px;margin:1px 4px 1px 0;border:1px solid var(--line);border-radius:5px;color:var(--mute);vertical-align:middle}
.where svg{width:11px;height:11px;flex:none} .where b{font-weight:600;letter-spacing:.02em;flex:none} .where.ll{color:var(--ink)} .where.off{opacity:.45;border-style:dashed}
.where .stale{width:6px;height:6px;border-radius:50%;background:var(--warn);flex:none}
@media (max-width:1100px){.tracks.lib th.wh{width:120px} .where{max-width:110px}}
.tracks.lib tbody tr{cursor:default;user-select:none;-webkit-user-select:none}
.tracks.lib tbody tr:hover td{background:var(--card2)}
.tracks.lib tbody tr.sel td{background:color-mix(in srgb,var(--accent) 22%,transparent)}
.tracks.lib tbody tr.sel:hover td{background:color-mix(in srgb,var(--accent) 28%,transparent)}
.tracks.lib tbody tr.sel td:first-child{box-shadow:inset 3px 0 0 var(--accent);color:var(--ink)}
.tracks.lib tbody tr.sel b{color:var(--ink)}
.tracks.lib td:first-child{border-radius:8px 0 0 8px} .tracks.lib td:last-child{border-radius:0 8px 8px 0}
.tracks th.sort{cursor:pointer;user-select:none} .tracks th.sort:hover{color:var(--ink)}
.tracks th.on{color:var(--ink)}
.tracks th.on::after{content:"";display:inline-block;margin-left:6px;border:4px solid transparent;border-bottom-color:currentColor;border-top:0;vertical-align:middle}
.tracks th.on.desc::after{border-bottom:0;border-top:4px solid currentColor}
.tracks tr.playing td b{color:var(--accent)}
.tracks td.i svg{width:15px;height:15px;color:var(--accent);margin-left:auto}
.lnk{cursor:pointer;border-radius:4px}
.lnk:hover{color:var(--ink);text-decoration:underline;text-underline-offset:2px;text-decoration-color:var(--faint)}
.tracks.lib td .lnk{color:var(--mute)}
.more-row{display:flex;align-items:center;justify-content:center;gap:10px;padding:10px}
.selbar{position:fixed;left:50%;bottom:22px;z-index:30;display:flex;align-items:center;gap:8px;
  padding:8px 8px 8px 16px;border-radius:16px;background:var(--card);border:1px solid var(--line2);box-shadow:0 18px 44px rgba(0,0,0,.4);
  transform:translate(-50%,calc(100% + 40px));opacity:0;pointer-events:none;transition:transform .26s cubic-bezier(.2,.8,.2,1),opacity .2s}
.selbar.show{transform:translate(-50%,0);opacity:1;pointer-events:auto}
.selbar b{font-size:13px;margin-right:6px;white-space:nowrap;font-variant-numeric:tabular-nums}
.has-mini .selbar{bottom:118px}

/* the mini-player: the track opens the panel; shuffle and repeat */
.ib.tog{width:30px;height:30px;color:var(--mute);position:relative}
.ib.tog svg{width:16px;height:16px;fill:none}
.ib.tog[aria-pressed=true]{color:var(--accent)}
.ib.tog[aria-pressed=true]::after{content:"";position:absolute;bottom:1px;left:50%;width:4px;height:4px;margin-left:-2px;border-radius:50%;background:currentColor}
.ib.tog .one{display:none;position:absolute;top:4px;right:3px;font:800 8px/1 -apple-system,system-ui,sans-serif;font-style:normal;background:var(--card);border-radius:3px;padding:1px}
.ib.tog[data-mode=one] .one{display:block}

/* the Now playing panel (was the queue drawer) */
.qd-scrim{position:fixed;inset:0;z-index:39;background:rgba(0,0,0,.28);opacity:0;pointer-events:none;transition:opacity .22s}
.qd-scrim.open{opacity:1;pointer-events:auto}
.np{display:flex;gap:16px;align-items:center;padding:16px 20px;border-bottom:1px solid var(--line)}
.np:empty{display:none}
.np-art{width:92px;height:92px;border-radius:14px;flex:none;overflow:hidden;background:var(--card3);display:grid;place-items:center;color:var(--mute);
  box-shadow:0 10px 26px rgba(0,0,0,.3);animation:fold .3s cubic-bezier(.2,.8,.2,1)}
.np-art img{width:100%;height:100%;object-fit:cover}
.np-art svg{width:30px;height:30px}
.np-t{min-width:0;flex:1}
.np-t b{display:block;font-size:16px;letter-spacing:-.01em;line-height:1.25;overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical}
.np-acts{display:flex;gap:2px;margin:8px 0 0 -6px;flex-wrap:wrap;align-items:center}
.np-acts .ib svg{width:17px;height:17px}
.np-acts .ib:not(.tog) svg{fill:none}
.np-seek{font-size:11px;font-weight:700;padding:3px 7px;border-radius:7px;height:28px;color:var(--mute)}
.qd-tabs{padding:10px 16px 2px;display:flex;align-items:center;justify-content:space-between;gap:8px}
.qd-roadmap{flex:1;min-height:0;display:flex;flex-direction:column;gap:10px;padding:10px 14px 14px;--rd:color-mix(in srgb,var(--ink) 24%,var(--card));--rd-side:color-mix(in srgb,var(--ink) 11%,var(--card))}
/* The queue as a road (/js/road.js). Everything hangs from the bottom of
   .rd-inner and is moved by transform; at rest nothing animates. */
.rd-card{display:flex;align-items:center;gap:10px;min-height:58px;padding:8px 12px;border-radius:12px;background:var(--card2);border:1px solid var(--line);flex:none}
.rd-ic svg{width:22px;height:22px;color:var(--accent)}
.rd-stage{position:relative;flex:1;min-height:120px}
.rd-view{position:absolute;inset:0;overflow:hidden auto;overscroll-behavior:contain;scrollbar-width:none;
  -webkit-mask:linear-gradient(transparent,#000 28px);mask:linear-gradient(transparent,#000 28px)}
.rd-view::-webkit-scrollbar{display:none}
.rd-inner{position:relative;overflow:hidden}
.rd-roads{position:absolute;inset:0}
.rd-roads path{fill:none;stroke-width:14;stroke-linejoin:round}
.rd-main{stroke:var(--rd)} .rd-side{stroke:var(--rd-side)}
.rd-roads .rd-way{stroke:var(--accent);stroke-width:4;opacity:.7}
.rd-driven{position:absolute;width:14px;border-radius:7px;background:var(--accent)}
.rd-inner>button,.rd-name,.rd-arrow{position:absolute;left:0;bottom:0}
.rd-inner>button,.rd-name{transition:transform .32s cubic-bezier(.2,.8,.2,1),opacity .2s,width .2s,height .2s}
.rd-stop{padding:0;border:0;border-radius:11px;background:none;box-shadow:0 0 0 4px var(--card);cursor:pointer;overflow:visible}
.rd-stop .cover{width:100%;height:100%;border-radius:11px;overflow:hidden}
.rd-stop.next{box-shadow:0 0 0 2.5px var(--accent),0 0 0 6px var(--card)}
.rd-stop.dim{background:var(--card)} .rd-stop.dim .cover{opacity:.35}
.rd-sign.known{padding:0;overflow:hidden} .rd-sign.known .cover{width:100%;height:100%;border-radius:10px;overflow:hidden}
.rd-sign.busy{opacity:.6}
.rd-inner.turning>button,.rd-inner.turning>.rd-name{transition:none;transform-origin:0 100%}
.rd-on{flex:none;max-width:45%;padding:4px 10px;border-radius:999px;background:var(--accent-soft);color:var(--ink);font-size:12px;font-weight:650}
.rd-says{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)}
.rd-stop.gone,.rd-name.gone{opacity:0;pointer-events:none}
.rd-sign{width:36px;height:36px;padding:0;border:0;border-radius:10px;display:grid;place-items:center;background:var(--card3);color:var(--ink);box-shadow:0 0 0 4px var(--card);cursor:pointer}
.rd-sign svg{width:20px;height:20px}
.rd-sign:hover{background:color-mix(in srgb,var(--ink) 20%,var(--card3))}
.rd-sign.on{background:var(--accent);color:var(--accent-ink);box-shadow:0 0 0 4px var(--card),0 0 0 7px var(--accent-soft)}
.rd-stop:focus-visible,.rd-sign:focus-visible{outline:2px solid var(--accent);outline-offset:4px}
.rd-name{pointer-events:none;line-height:1.25;height:35px;display:flex;flex-direction:column;justify-content:center}
.rd-name b{font-size:13px} .rd-name small{font-size:11.5px;color:var(--mute)}
.rd-arrow{width:38px;height:38px;border-radius:50%;background:var(--accent);color:var(--accent-ink);display:grid;place-items:center;box-shadow:0 0 0 4px var(--card);cursor:grab;touch-action:none}
.rd-arrow::after{content:'';position:absolute;inset:-6px}
.rd-arrow svg{width:23px;height:23px}
.rd-arrow.drag{cursor:grabbing;box-shadow:0 0 0 4px var(--card),0 0 0 10px var(--accent-soft)}
.rd-name.rd-now{transition:none}
.rd-inner.glide .rd-arrow,.rd-inner.glide .rd-now{transition:transform .34s cubic-bezier(.2,.8,.2,1)}
.rd-inner.glide .rd-driven{transition:height .34s cubic-bezier(.2,.8,.2,1)}
.rd-home{position:absolute;left:50%;bottom:10px;transform:translateX(-50%);display:inline-flex;gap:6px;align-items:center;background:var(--accent);color:var(--accent-ink);border-color:transparent}
.rd-home svg{width:15px;height:15px}
.rd-foot{display:flex;gap:8px;align-items:center;min-height:36px;flex:none}
.rd-foot button{justify-content:center}
.rd-card button svg{width:17px;height:17px}
@media (prefers-reduced-motion:reduce){.rd-inner *{transition:none!important}}
.qd-find{position:relative;padding:10px 14px 4px}
/* Lyrics (5.1): the line playing lit and kept in the middle, beside a
   half-disc on the drawer's edge; a click on a line plays from there. The
   space around the lines is in .ly-lines, not here: browsers measure a sticky
   element's place from inside the scroller's padding. */
.qd-lyrics{flex:1;overflow:hidden auto;position:relative;container-type:size;padding:0 18px;outline:none;scroll-behavior:auto}
.ly-head{position:sticky;top:0;z-index:1;display:flex;align-items:center;gap:8px;padding:10px 0 6px;background:var(--card)}
.ly-lines{display:flex;flex-direction:column;gap:2px;padding:calc(50cqh - 40px) 0 50cqh}
.ly-mark{position:sticky;top:50%;height:0;pointer-events:none}
.ly-mark i{position:absolute;left:-18px;top:-10px;width:10px;height:20px;border-radius:0 10px 10px 0;background:var(--accent);
  transform-origin:left center;transition:transform .22s cubic-bezier(.2,.8,.2,1)}
.ly-mark.aside i{transform:scaleX(.25)}
@media (prefers-reduced-motion:reduce){.ly-line,.ly-mark i{transition:none}}
.ly-line{all:unset;box-sizing:border-box;cursor:pointer;display:block;padding:5px 8px;margin:0 -8px;border-radius:10px;
  font-size:19px;line-height:1.3;font-weight:700;letter-spacing:-.01em;color:var(--mute);opacity:.55;
  transition:opacity .35s,color .35s,transform .35s cubic-bezier(.2,.8,.2,1);transform-origin:left center}
.ly-line.past{opacity:.35}
.ly-line.now{opacity:1;color:var(--ink);transform:scale(1.03)}
.ly-line:hover{opacity:.9;background:var(--card2)}
.ly-line:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
.ly-line.gap{cursor:default;font-size:15px;opacity:.3}
.ly-line.gap:hover{background:none}
.ly-plain{white-space:pre-wrap;font-size:15px;line-height:1.55;color:var(--ink);padding:8px 0 40cqh}
.ly-follow{position:sticky;bottom:14px;display:block;margin:0 auto;padding:7px 14px;border-radius:99px;border:1px solid var(--line);
  background:var(--card);color:var(--ink);font-size:12.5px;font-weight:600;cursor:pointer;box-shadow:0 4px 18px rgba(0,0,0,.18)}
.ly-follow[hidden]{display:none}
.ly-wait{display:flex;align-items:center;gap:10px;padding:28px 4px;color:var(--mute);font-size:13px;
  animation:ly-in .15s .3s both} /* kept words are here before it shows */
@keyframes ly-in{from{opacity:0}}
.ly-wait .spin{width:14px;height:14px;border-radius:50%;border:2px solid var(--line);border-top-color:var(--accent);animation:ly-spin .8s linear infinite}
@keyframes ly-spin{to{transform:rotate(360deg)}}
.qd-lyrics .empty{padding-top:36px}
.qd-lyrics .empty span{display:block;margin:4px 0 12px}
.ly-edit{width:100%;box-sizing:border-box;font:13px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;padding:10px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:var(--ink);resize:vertical}
.ly-lib p{margin:0 0 12px}
.ly-prog{display:flex;flex-direction:column;gap:6px;margin:0 0 12px}
.ly-prog progress{width:100%}
.ly-lib .ly-err{color:var(--bad)}
.qd-found{position:absolute;left:14px;right:14px;top:calc(100% + 2px);z-index:2;max-height:300px;overflow:auto;padding:4px;border-radius:12px;
  background:var(--card);border:1px solid var(--line2);box-shadow:0 16px 40px rgba(0,0,0,.35);
  opacity:0;transform:translateY(-4px);pointer-events:none;transition:opacity .15s,transform .15s}
.qd-found.show{opacity:1;transform:none;pointer-events:auto}
.qf{display:flex;align-items:center;gap:4px;padding:5px 4px 5px 10px;border-radius:8px;min-width:0}
.qf:hover{background:var(--card2)}
.qf .t{flex:1;min-width:0}
.qf .t b{display:block;font-size:12.5px;font-weight:600}
.qf .t small{display:block;font-size:11.5px;color:var(--mute)}
.qd-head #qdMore:empty{display:none}

/* Phase B shared components: modal confirm, reusable sheet, manifest form, field errors */
.field-err{color:var(--bad);font-size:12px;margin-top:4px;width:100%}
input.invalid,select.invalid,textarea.invalid{border-color:var(--bad)!important}
.modal-scrim{position:fixed;inset:0;z-index:80;background:rgba(0,0,0,.48);backdrop-filter:blur(4px);
  display:grid;place-items:center;padding:20px;animation:fade .15s ease}
.modal{width:min(420px,100%);background:var(--card);border:1px solid var(--line2);border-radius:16px;
  padding:20px;box-shadow:0 24px 64px rgba(0,0,0,.5)}
.modal-head{display:flex;align-items:center;gap:12px}
.modal-head h2{margin:0;font-size:16px;letter-spacing:-.01em}
.modal-body{margin:12px 0 0;font-size:13.5px;line-height:1.5;color:var(--mute);white-space:pre-line}
.modal-foot{display:flex;justify-content:flex-end;gap:8px;margin-top:18px}
.sheet-scrim{position:fixed;inset:0;z-index:59;background:rgba(0,0,0,.32);opacity:0;pointer-events:none;transition:opacity .2s}
.sheet-scrim.open{opacity:1;pointer-events:auto}
.sheet{position:fixed;top:0;right:0;bottom:0;z-index:60;width:min(460px,94vw);background:var(--card);
  border-left:1px solid var(--line2);box-shadow:-18px 0 48px rgba(0,0,0,.35);
  display:flex;flex-direction:column;transform:translateX(100%);transition:transform .24s cubic-bezier(.2,.8,.2,1)}
.sheet.open{transform:none}
.sheet-head{display:flex;align-items:flex-start;gap:12px;padding:18px 20px;border-bottom:1px solid var(--line)}
.sheet-head h2{margin:0;font-size:16px}
.sheet-body{flex:1;overflow:auto;padding:18px 20px}
.song-head{display:flex;gap:14px;align-items:center;margin-bottom:6px}
.song-sec{margin-top:18px} .song-sec-h{display:flex;align-items:baseline;gap:8px;margin-bottom:8px} .song-sec-h h3{font-size:13px;margin:0}
.song-dl{display:grid;grid-template-columns:120px 1fr;gap:6px 12px;margin:0;font-size:13px} .song-dl dt{color:var(--mute)} .song-dl dd{margin:0;overflow-wrap:anywhere}
.song-dl dd.lyrics{white-space:pre-wrap;max-height:160px;overflow:auto;font-size:12px}
.song-file{padding:8px 10px;border:1px solid var(--line);border-radius:8px;margin-bottom:6px;display:grid;gap:2px} .song-file.off{opacity:.55;border-style:dashed}
.song-file svg{width:13px;height:13px}
.song-rev{padding:8px 0;border-top:1px solid var(--line)} .song-rev:first-of-type{border-top:0}
.song-plays{margin-top:6px;display:grid;gap:2px}
.sheet-foot{display:flex;justify-content:flex-end;gap:8px;padding:14px 20px;border-top:1px solid var(--line)}
.sheet-foot[hidden]{display:none}
.mf-root{display:flex;flex-direction:column;gap:16px}
.mf-row{align-items:flex-start;gap:16px}
.mf-meta{flex:1;min-width:0}
.mf-meta .t{display:flex;align-items:center;gap:6px;flex-wrap:wrap}
.mf-help-btn{width:22px;height:22px;padding:0;color:var(--mute)}
.mf-help-btn svg{width:14px;height:14px}
.mf-help{margin-top:6px;padding:8px 10px;border-radius:10px;background:var(--card2);font-size:12px;line-height:1.45;color:var(--mute)}
.mf-reason{margin-top:4px}
.mf-phone-only{opacity:.72}
.mf-ctl{flex:none;display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.mf-range{display:flex;align-items:center;gap:10px;min-width:190px}
.mf-range input[type=range]{flex:1}
.mf-val{min-width:44px;text-align:right}
.mf-secret{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.mf-wide{flex-direction:column;align-items:stretch}
.mf-wide .mf-ctl{flex:1;display:block}
.mf-long{display:flex;flex-direction:column;gap:10px}
.mf-long textarea{min-height:96px}
.mf-presets{display:flex;flex-wrap:wrap;gap:8px}
.mf-presets .chip.on{border-color:var(--accent);color:var(--accent)}
.mf-presets .chip.mute{color:var(--mute)}
.cfg-editor{width:100%;min-height:58vh;font:12px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;white-space:pre;tab-size:2}
.care-row{display:flex;flex-wrap:wrap;align-items:center;gap:10px 14px;padding:12px 0;border-top:1px solid var(--line)}
.care-row:first-child{border-top:0;padding-top:0}
/* The text keeps room to read; in a narrow pane the buttons go below it, on the right (5.3 fixes HB1) */
.care-row .grow{flex:1 1 160px;min-width:0}
.care-row .btns{margin-left:auto;justify-content:flex-end}

/* Sound: the equalizer and Punch on one graph (/js/sound.js), its presets
   and Punch's fine tuning */
.dsp-select{font:inherit;font-size:12.5px;font-weight:600;color:var(--ink);background-color:color-mix(in srgb,var(--ink) 7%,transparent);border:1px solid transparent;
  border-radius:20px;padding:7px 32px 7px 14px;outline:none;cursor:pointer}
.dsp-select:focus{border-color:var(--accent);box-shadow:0 0 0 3px var(--accent-soft)}
.snd-top{display:flex;align-items:center;gap:10px 22px;flex-wrap:wrap;margin-bottom:12px}
.snd-top .seg{margin-left:auto}
.snd-sw{display:inline-flex;align-items:center;gap:9px;font-size:13px;font-weight:600;cursor:pointer}
.sg-wrap{position:relative;background:var(--card2);border:1px solid var(--line);border-radius:14px;height:302px;overflow:hidden}
.sg{display:block;touch-action:pan-y;user-select:none;-webkit-user-select:none}
.sg text{font-size:10px;font-variant-numeric:tabular-nums}
.sg .ax{fill:var(--mute)}
.sg .band{fill:var(--ink);font-size:11px;font-weight:650}
.sg .band.idle{fill:var(--mute)}
.sg .grid{stroke:var(--line);stroke-width:1}
.sg .zero{stroke:var(--line2);stroke-width:1.2}
.sg .edge{stroke:var(--mute);stroke-opacity:.6}
.sg .edge.far{stroke-opacity:.25}
.sg .reach{fill-opacity:.07}
.sg .aim{fill:none;stroke-width:1.3;stroke-opacity:.85}
.sg .aim.far{stroke-opacity:.45}
.sg .reach.lift,.sg .fill.lift{fill:var(--accent)} .sg .aim.lift{stroke:var(--accent)}
.sg .reach.cut,.sg .fill.cut{fill:var(--blue)} .sg .aim.cut{stroke:var(--blue)}
.sg .reach.idle{fill:var(--mute)} .sg .aim.idle{stroke:var(--mute)}
.sg .fill{fill-opacity:.42}
.sg .eq{fill:none;stroke:var(--ink);stroke-width:2.4;stroke-linejoin:round}
.sg .eq.far{stroke-width:1.6}
.sg .eq.off{stroke:var(--mute)}
.sg .eq.waits{stroke:var(--mute);stroke-opacity:.45;stroke-width:1.4}
.sg .track{fill:var(--card3)} .sg .head{fill:var(--mute)} .sg .lim{fill:var(--blue)}
.sg .lvl{fill:var(--mute)} .sg .lvl.over{fill:var(--accent)} .sg .avg{fill:var(--ink)}
.sg .grip{outline:none;cursor:ns-resize;touch-action:none}
.sg .grip.split{cursor:ew-resize}
.sg .grip.off{cursor:default;touch-action:auto}
.sg .hit{fill:transparent}
.sg .gain .knob{fill:var(--card2);stroke:var(--ink);stroke-width:2.4}
.sg .amount .knob{fill:var(--mute)} .sg .amount.lift .knob{fill:var(--accent)} .sg .amount.cut .knob{fill:var(--blue)}
.sg .split .knob{fill:var(--mute)}
.sg .grip.off .knob{fill:var(--faint);stroke:none}
.sg .grip.held .knob,.sg .grip:not(.off):hover .knob,.sg .grip:focus-visible .knob{stroke:var(--ink);stroke-width:3.4}
.sg-tip{position:absolute;left:0;top:0;pointer-events:none;white-space:pre;background:var(--ink);color:var(--bg);font-size:12px;font-weight:700;
  padding:4px 9px;border-radius:8px}
.snd-foot{display:flex;align-items:center;justify-content:space-between;gap:12px;min-height:34px;margin-top:8px}
.snd-foot button{flex:none;touch-action:none;user-select:none;-webkit-user-select:none}
.snd-foot button.held{background:var(--accent);color:var(--accent-ink)}
.snd-presets{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:10px 28px;margin-top:12px;padding-top:14px;border-top:1px solid var(--line)}
.snd-preset{display:flex;align-items:center;gap:8px}
.snd-preset label{font-size:13px;font-weight:600;flex:none;width:52px}
.snd-preset select{flex:1;min-width:0}
.snd-tune{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:4px 32px}
.dsp-row{display:grid;grid-template-columns:1fr auto;grid-template-rows:auto 1fr auto;gap:0 10px;padding:9px 0}
.dsp-row input[type=range]{grid-column:1/-1;width:100%;margin:6px 0 0;accent-color:var(--accent);cursor:pointer}
.dsp-row .x{grid-column:1/-1;font-size:12px;color:var(--mute)}
.dsp-lbl{font-size:13px;font-weight:600}
.dsp-val{font-size:12.5px;color:var(--mute);text-align:right}

/* Metadata */
.tag-field{display:flex;flex-direction:column;gap:5px}
.tag-field label{color:var(--mute)}
/* The Edit (5.3) */
.edit-form{display:flex;flex-direction:column;gap:13px}
.edit-form .tag-field{min-width:0}
.edit-form .tag-field input,.edit-form .tag-field select{width:100%}
.edit-form .tag-field select{border-radius:10px;padding-left:11px}
.edit-form .meta-grid2{align-items:start}
.edit-error{padding:9px 12px;border-radius:10px;font-size:12.5px;color:var(--bad);background:color-mix(in srgb,var(--bad) 12%,transparent)}
.edit-error[hidden]{display:none}
.edit-note.bad{color:var(--bad)}
.edit-foot{margin:2px 0 0;line-height:1.45}
.linkish{all:unset;cursor:pointer;color:var(--accent);font-weight:600}
.linkish:hover{text-decoration:underline} .linkish:focus-visible{outline:2px solid var(--accent);outline-offset:2px;border-radius:3px}
.edit-names{display:flex;flex-wrap:wrap;gap:6px;padding:6px;border:1px solid var(--line);border-radius:10px;background:var(--card2);cursor:text}
.edit-names:focus-within{border-color:var(--accent)}
.edit-names .chip{padding:0 4px 0 10px;gap:2px;background:var(--card);max-width:100%}
.edit-names .edit-name,.edit-names .edit-x{all:unset;cursor:pointer;min-width:0}
.edit-names .edit-name{padding:4px 0;overflow-wrap:anywhere}
.edit-names .edit-x{display:grid;place-items:center;width:20px;height:20px;border-radius:50%;flex:none}
.edit-names .edit-x svg{width:11px;height:11px}
.edit-names .edit-x:hover{background:var(--card2)}
.edit-names button:focus-visible{outline:2px solid var(--accent);outline-offset:1px;border-radius:6px}
.tag-field .edit-names input,.edit-names input{flex:1;width:auto;min-width:130px;border:0;background:none;padding:3px 6px;box-shadow:none;outline:0}
.edit-pic{display:flex;flex-direction:column;gap:12px;border:1px solid transparent;border-radius:12px;transition:border-color .15s,background .15s}
.edit-pic.drop{border-color:var(--accent);background:color-mix(in srgb,var(--accent) 8%,transparent)}
.edit-art{flex:none} .edit-art .cover{width:104px;height:104px;border-radius:10px} .edit-art .cover.artist{border-radius:50%}
.edit-art .cover img,.tc-opt .cover img{object-fit:cover}
.edit-pic-btns{display:flex;flex-wrap:wrap;gap:8px}
.edit-online{display:flex;flex-direction:column;gap:10px;max-height:44vh;overflow:auto}
.edit-online[hidden]{display:none}
.edit-online input{flex:1;min-width:0}
.edit-seg button{white-space:nowrap}
.edit-part{display:flex;flex-direction:column;gap:9px;padding-top:12px;border-top:1px solid var(--line)}
.edit-part h4{margin:0;font-size:13px}
.edit-part .btn,.edit-part>button{align-self:flex-start}
.edit-joint{display:flex;flex-direction:column;gap:7px}
.edit-choice{all:unset;box-sizing:border-box;cursor:pointer;display:flex;flex-direction:column;gap:2px;width:100%;padding:10px 12px;margin-top:8px;border:1px solid var(--line);border-radius:10px}
.edit-choice:hover,.edit-choice:focus-visible{border-color:var(--accent)}
/* What was found online, to pick from */
.tc-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(96px,1fr));gap:10px}
.tc-opt{all:unset;cursor:pointer;display:grid;grid-template-columns:minmax(0,1fr);align-content:start;gap:3px;min-width:0;border-radius:10px;padding:4px;border:1px solid transparent}
.tc-opt:hover{border-color:var(--line)}
.tc-opt:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
.tc-opt.on{border-color:var(--accent)}
.tc-opt .cover{width:100%;aspect-ratio:1/1;height:auto;border-radius:8px}
.tc-opt .cover.artist{border-radius:50%}

/* Phase B9: Jarvis assistant chat */
.jarvis-shell{display:flex;flex-direction:column;height:calc(100vh - 198px);min-height:380px;padding:0;overflow:hidden}
.jarvis-thread{flex:1;overflow:auto;padding:18px;display:flex;flex-direction:column;gap:12px}
.jarvis-empty{margin:auto;text-align:center;max-width:460px;padding:20px 12px}
.jarvis-orb{width:56px;height:56px;border-radius:50%;margin:0 auto 12px;display:grid;place-items:center;font-size:24px;
  background:var(--accent-soft);color:var(--accent);border:1px solid color-mix(in srgb,var(--accent) 45%,transparent)}
.jarvis-prompts{display:flex;flex-wrap:wrap;gap:8px;justify-content:center;margin-top:14px}
.jarvis-row{display:flex}
.jarvis-row.user{justify-content:flex-end}
.jarvis-row.bot{justify-content:flex-start}
.jarvis-bubble{max-width:min(78%,680px);padding:11px 14px;border-radius:14px;border:1px solid var(--line);background:var(--card2);font-size:13.5px;line-height:1.5}
.jarvis-row.user .jarvis-bubble{background:var(--accent-soft);border-color:color-mix(in srgb,var(--accent) 40%,transparent)}
.jarvis-bubble.live{border-style:dashed}
.jarvis-text p{margin:0 0 6px}
.jarvis-text p:last-child{margin-bottom:0}
.jarvis-text code{background:var(--card3);padding:1px 5px;border-radius:5px;font-size:12px}
.jarvis-text a{color:var(--accent);text-decoration:underline}
.jarvis-md-list{margin:4px 0 6px 18px;padding:0}
.jarvis-gap{height:6px}
.jarvis-trail{margin-bottom:8px;font-size:12px;color:var(--mute)}
.jarvis-trail summary{cursor:pointer;user-select:none}
.jarvis-trail ul,.jarvis-live-steps{list-style:none;margin:6px 0 0;padding:0;display:flex;flex-direction:column;gap:4px;font-size:12px}
.jarvis-trail li,.jarvis-live-steps li{display:flex;align-items:baseline;gap:6px}
.jarvis-trail li.ok .t-mark,.jarvis-live-steps li.done .t-mark{color:var(--ok)}
.jarvis-trail li.fail .t-mark,.jarvis-live-steps li.failed .t-mark{color:var(--bad)}
.jarvis-live-steps li.running .t-mark{color:var(--accent)}
.jarvis-opts{display:flex;flex-wrap:wrap;gap:6px;margin-top:10px}
.jarvis-acts{display:flex;justify-content:flex-end;margin-top:4px}
.jarvis-composer{border-top:1px solid var(--line);padding:12px 14px;background:var(--card);display:flex;flex-direction:column;gap:8px}
.jarvis-composer textarea{width:100%;resize:none;border:1px solid var(--line);background:var(--card2);color:var(--ink);
  border-radius:10px;padding:10px 12px;font:inherit;font-size:13.5px;line-height:1.45;outline:none}
.jarvis-composer textarea:focus{border-color:var(--accent)}
.jarvis-comp-foot{display:flex;align-items:center;gap:10px;flex-wrap:wrap}
@keyframes fade{from{opacity:0}to{opacity:1}}

/* ── page anatomy (3.3, see DESIGN.md) ── */
/* A page: optional compact .page-bar / sticky .toolbar, then .sec sections,
   each with a .sec-head; the active title sits in .topbar next to the icon. */
.toolbar{position:sticky;top:var(--top);z-index:6;margin:0 -24px 12px;padding:10px 24px;background:var(--bg);border-bottom:1px solid transparent}
section.page>.toolbar:first-child{margin-top:-16px}
.toolbar.stuck{border-bottom-color:var(--line)}
.dev-panel>.sec:first-child{margin-top:8px}
/* Tools says what each tab is for in its page bar (5.3). */
.dev-panel>.sec:first-child>.sec-head{display:none}
.dev-panel [id]{scroll-margin-top:72px}
@media (max-width:860px){.toolbar{margin:0 -16px 12px;padding:10px 16px;top:var(--top)}}
.sec{margin-top:32px;scroll-margin-top:16px;border-radius:var(--r)}
section.page>.sec:first-child,.page-bar+.sec,.page-bar+.toolbar+.sec,.dev-cards+.sec{margin-top:20px}
.sec-head{display:flex;align-items:flex-end;gap:12px;margin:0 2px 12px}
.sec-head h2{font-size:17px;font-weight:650;letter-spacing:-.015em;margin:0;line-height:1.25}
.sec-head p{margin:2px 0 0;font-size:12.5px;color:var(--mute)}
.sec-head .right{margin-left:auto;display:flex;gap:6px;align-items:center}
.sec-head .right:empty{display:none}
.sec.flash>.sec-head h2{color:var(--accent);transition:color .3s}
.sub-head{font-size:13px;font-weight:600;color:var(--mute);margin:22px 2px 10px}
.sec-head+.sub-head{margin-top:4px}
.state{display:flex;flex-direction:column;align-items:center;text-align:center;gap:6px;padding:28px 16px;color:var(--mute);font-size:13px}
.state>svg{width:26px;height:26px;opacity:.7}
.state b{color:var(--ink);font-size:14px;font-weight:600}
.state .btns{margin-top:8px;justify-content:center}
.state.loading>svg{animation:spin 1.1s linear infinite}
@keyframes spin{to{transform:rotate(360deg)}}
details.adv.flush{margin-top:0}
button.badge{cursor:pointer;font:inherit;font-size:11px;font-weight:650}

/* Network (5.0 C2): this computer, wired to every other device */
.net{display:grid;grid-template-columns:minmax(180px,240px) 1fr;align-items:center;gap:0;margin-bottom:16px}
.net-spokes{display:flex;flex-direction:column;gap:8px;border-left:2px solid var(--line2);padding:4px 0}
.net-spoke{display:flex;align-items:center;min-width:0}
.net-wire{flex:1;min-width:60px;position:relative;border-top:2px solid color-mix(in srgb,var(--ok) 55%,transparent);margin:0 10px 0 0}
.net-wire span{position:absolute;left:50%;bottom:3px;transform:translateX(-50%);font-size:11px;color:var(--mute);white-space:nowrap;max-width:100%;overflow:hidden;text-overflow:ellipsis}
.net-spoke.off .net-wire{border-top-style:dashed;border-top-color:var(--line2)}
.net-spoke.bad .net-wire{border-top-color:color-mix(in srgb,var(--warn) 60%,transparent)}
.net-node{display:flex;align-items:center;gap:10px;min-width:0;width:min(300px,100%);flex:none;padding:8px 10px;border-radius:12px;background:var(--card2);border:1px solid var(--line);color:inherit;font:inherit;text-align:left;cursor:pointer}
.net-node:hover{border-color:var(--line2)}
.net-node .dev-ico{width:34px;height:34px;border-radius:10px}
.net-node .dev-ico svg{width:17px;height:17px}
.net-node b{display:block;font-size:13.5px;font-weight:600}
.net-node small{display:block;font-size:11.5px;color:var(--mute)}
.net-hub{margin-right:-1px}
.net-hub .net-node{width:100%;border-color:color-mix(in srgb,var(--blue) 40%,transparent)}
.net-empty{font-size:12.5px;color:var(--mute);padding:8px 12px}
@media (max-width:700px){.net{grid-template-columns:1fr}.net-hub{margin:0 0 8px}.net-spokes{margin-left:18px}}

/* Network workspace + animated topology graph (5.2) */
/* The Hub: one line on top, then the Map or Devices. Both fit the window;
   in Devices only the right side scrolls. */
.hub-top{display:flex;align-items:center;gap:12px;flex-wrap:wrap;margin-bottom:12px;min-height:38px}
.hub-top .syncline{flex:1;min-width:220px;padding:0;gap:10px}
.hub-top .syncline .t{flex:0 1 auto;display:flex;align-items:baseline;gap:8px;min-width:0;white-space:nowrap;overflow:hidden}
.hub-top .syncline b{font-size:13.5px}
.hub-top .syncline small{margin:0;overflow:hidden;text-overflow:ellipsis}
.hub-top .sl-ic{width:28px;height:28px}
.hub-top .sl-ic svg{width:15px;height:15px}
#hubNeeds{cursor:pointer}
#hubNeeds.ok{background:none;color:var(--mute)}
.net-workspace{display:flex;flex-direction:column;gap:12px}
.hub-dev{display:grid;grid-template-columns:230px minmax(0,1fr);gap:14px;align-items:start}
.hub-dev[hidden],.hub-dev-cols[hidden]{display:none}
.hub-dev-list{padding:8px;display:flex;flex-direction:column;gap:2px}
.hub-dev-row{display:flex;align-items:center;gap:10px;width:100%;padding:8px;border:0;border-radius:11px;background:none;color:var(--ink);text-align:left}
.hub-dev-row .dev-ico{width:34px;height:34px;border-radius:10px}
.hub-dev-row .dev-ico svg{width:17px;height:17px}
.hub-dev-row b,.hub-dev-row small{display:block}
.hub-dev-row b{font-size:13.5px;font-weight:600}
.hub-dev-row small{font-size:11.5px;color:var(--mute);font-weight:400}
.hub-dev-row:hover{background:var(--card2)}
.hub-dev-row.on{background:var(--card2);box-shadow:inset 0 0 0 1px var(--line)}
.hub-dev-main{min-width:0;display:flex;flex-direction:column;gap:14px}
.hub-dev-cols{display:grid;grid-template-columns:repeat(auto-fit,minmax(340px,1fr));gap:14px;align-items:start}
#hubDevCtrls[hidden],#layBody:not(:has(.card)),#layBody[hidden],#layMine[hidden],#layPhone[hidden]{display:none}
@media (max-width:1020px){.hub-dev{grid-template-columns:minmax(0,1fr)}.hub-dev-list{flex-direction:row;overflow-x:auto}.hub-dev-row{width:auto;flex:none;max-width:230px}}
@media (min-width:1021px) and (min-height:600px){
  .hub-home{--hub-h:calc(100vh - var(--top) - 84px)}
  body:has(.mini:not([hidden])) .hub-home{--hub-h:calc(100vh - var(--top) - 176px)}
  .hub-map:not([hidden]){display:flex;flex-direction:column;height:var(--hub-h)}
  .hub-map .net-workspace{flex:1;min-height:0}
  .hub-map .net.ng-card{flex:1;min-height:0}
  .hub-map .ng-stage{min-height:0;overflow:hidden}
  .hub-map svg.ng{height:100%;max-height:none}
  .hub-dev-list{max-height:var(--hub-h);overflow:auto}
  .hub-dev-main{max-height:calc(var(--hub-h) + 12px);overflow:auto;margin:0 -12px;padding:0 12px 12px}
  body.has-mini[data-page=hub]:has(#hubHome:not([hidden])) .content{padding-bottom:96px}
  .hub-dev-main>*{flex:none}
}
.net.ng-card{display:flex;flex-direction:column;padding:14px 16px 10px;background:
  radial-gradient(circle at 50% 45%,color-mix(in srgb,var(--blue) 7%,transparent),transparent 62%),var(--card)}
.ng-head{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;margin-bottom:6px}
.ng-legend{display:flex;flex-wrap:wrap;gap:4px 12px;font-size:11px;color:var(--mute)}
.ng-legend span{display:inline-flex;align-items:center;gap:5px}
.ng-legend svg{overflow:visible}
.ng-stage{width:100%;flex:1;display:flex;align-items:center;border-radius:14px;padding:6px 4px;
  background:radial-gradient(color-mix(in srgb,var(--ink) 8%,transparent) 1px,transparent 1px) 0 0/18px 18px;
  border:1px solid color-mix(in srgb,var(--line) 65%,transparent)}
svg.ng{display:block;width:100%;height:auto;max-height:390px;overflow:visible;user-select:none}
.ng-bar{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.ng-foot{display:flex;align-items:center;justify-content:center;gap:6px 14px;flex-wrap:wrap;padding-top:6px}
.ng-foot button{padding:2px 9px;font-size:12px}
.ng-node{cursor:pointer;transition:transform .6s cubic-bezier(.22,1,.36,1),opacity .35s;outline:none}
.ng-aura{fill:color-mix(in srgb,var(--ok) 12%,transparent);opacity:0;transform-origin:0 0;transition:opacity .3s ease}
.ng-node.s-up .ng-aura{opacity:.35}
.ng-node.is-busy .ng-aura{opacity:.8;animation:ng-glow 1.6s ease-in-out infinite alternate}
.ng-node.here .ng-aura{fill:color-mix(in srgb,var(--blue) 14%,transparent)}
.ng-node.is-charging .ng-aura{fill:color-mix(in srgb,var(--ok) 18%,transparent);opacity:.8}
.ng-node.is-sel .ng-aura{opacity:.9}
.ng-sel-ring{fill:none;stroke:var(--accent);stroke-width:1.8;stroke-dasharray:5 4;opacity:0;transform-origin:0 0;transition:opacity .25s ease}
.ng-node.is-sel .ng-sel-ring{opacity:.95}
.ng-dot{fill:var(--card2);stroke:var(--line2);stroke-width:1.5;transform-origin:0 0;transition:r .4s,stroke .25s,fill .25s,transform .22s cubic-bezier(.22,1,.36,1)}
.ng-node:hover .ng-dot{transform:scale(1.06)}
.ng-ic{color:var(--mute);pointer-events:none;transition:color .2s}
.ng-node.s-up .ng-dot{stroke:color-mix(in srgb,var(--ok) 40%,var(--line2));fill:color-mix(in srgb,var(--ok) 7%,var(--card2))}
.ng-node.s-up .ng-ic{color:var(--ink)}
.ng-node.here .ng-dot{stroke:var(--blue);stroke-width:2;fill:color-mix(in srgb,var(--blue) 14%,var(--card2))}
.ng-node.here .ng-ic{color:var(--blue)}
.ng-node.s-asleep .ng-dot{stroke:var(--teal);stroke-dasharray:3 3}
.ng-node.s-away{opacity:.58}
.ng-node.s-away .ng-dot{fill:none;stroke-dasharray:2 3}
.ng-node:hover .ng-dot,.ng-node:focus-visible .ng-dot{stroke:var(--ink)}
.ng-node.is-sel .ng-dot{stroke:var(--accent);stroke-width:2.2}
.ng-name{font-size:13px;font-weight:600;fill:var(--ink)}
.ng-sub{font-size:11px;fill:var(--mute)}
.ng-place{font-size:10.5px;fill:var(--blue)}
.ng-name,.ng-sub,.ng-place{paint-order:stroke;stroke:var(--card);stroke-width:4px;stroke-linejoin:round}
.ng-badge rect{fill:var(--card3);stroke:var(--line2);stroke-width:1}
.ng-badge text{font-size:10.5px;font-weight:700;fill:var(--ink)}
.ng-badge.t-acc rect{fill:var(--accent);stroke:none}
.ng-badge.t-acc text{fill:var(--accent-ink)}
.ng-badge.t-ok rect{fill:color-mix(in srgb,var(--ok) 22%,var(--card));stroke:color-mix(in srgb,var(--ok) 55%,transparent)}
.ng-badge.t-ok text{fill:var(--ok)}
.ng-badge.t-warn rect{fill:color-mix(in srgb,var(--warn) 22%,var(--card));stroke:color-mix(in srgb,var(--warn) 55%,transparent)}
.ng-badge.t-warn text{fill:var(--warn)}
.ng-edge{cursor:pointer;outline:none}
.ng-hit{fill:none;stroke:transparent;stroke-width:16}
.ng-line{fill:none;stroke:var(--line2);stroke-width:1.2;transition:stroke 1.2s,stroke-width .35s,opacity 1.2s;stroke-linecap:round}
.ng-edge:hover .ng-line,.ng-edge:focus-visible .ng-line,.ng-edge.is-sel .ng-line{filter:brightness(1.35);stroke-width:3.5}
.ng-edge.is-sel .ng-elabel{fill:var(--ink);font-weight:650}
.p-cable .ng-line{stroke:var(--ng-rest);stroke-width:4.5}
.p-lan .ng-line{stroke:var(--ng-rest);stroke-width:2.2}
.p-direct .ng-line{stroke:var(--ng-rest);stroke-width:2;stroke-dasharray:7 5}
.p-relay .ng-line{stroke:var(--ng-rest);stroke-width:2.2;stroke-dasharray:.5 5}
.p-asleep .ng-line{stroke:var(--ng-rest);stroke-width:1.4;opacity:.45;stroke-dasharray:2 6}
.p-none .ng-line{stroke:var(--line2);stroke-width:1}
svg.ng[data-lens="music"] .ng-line{stroke:var(--series);stroke-dasharray:none;opacity:.8}
.ng-elabel{font-size:11px;fill:var(--mute);paint-order:stroke;stroke:var(--card);stroke-width:4px;stroke-linejoin:round;transition:fill .2s}
/* What moves: arrows the way it goes, over a line gone quiet */
.ng-flows,.ng-mark{pointer-events:none}
.ng-arrow{fill:none;stroke:var(--ng-flow);stroke-width:2.8;stroke-linecap:round;stroke-linejoin:round;filter:drop-shadow(0 0 1.5px var(--card)) drop-shadow(0 0 1px var(--card))}
.ng-light{fill:var(--ng-flow);stroke:color-mix(in srgb,var(--ng-flow) 28%,transparent);stroke-width:7}
/* At rest a link is muted, with only a hint of its colour; what moves on it
   gives it one, swinging between two hues. */
.ng-edge{--ng-tint:var(--ok);--ng-rest:color-mix(in srgb,var(--ng-tint) 38%,var(--mute))}
.ng-edge.p-direct{--ng-tint:var(--blue)}
.ng-edge.p-relay{--ng-tint:var(--violet)}
.ng-edge.p-asleep{--ng-tint:var(--teal)}
.f-sync,.ng-arrow.sync{--ng-flow:color-mix(in srgb,var(--ok) 80%,var(--mute));--ng-flow2:color-mix(in srgb,var(--teal) 85%,var(--mute))}
.f-stream,.ng-arrow.stream{--ng-flow:color-mix(in srgb,var(--accent) 80%,var(--mute));--ng-flow2:color-mix(in srgb,var(--warn) 85%,var(--mute))}
.f-transfer,.ng-arrow.transfer{--ng-flow:color-mix(in srgb,var(--teal) 80%,var(--mute));--ng-flow2:color-mix(in srgb,var(--violet) 75%,var(--mute))}
svg.ng .ng-edge.moving .ng-line{stroke:var(--ng-flow);opacity:.5;animation:ng-hue 1.6s ease-in-out infinite alternate}
.ng-edge.moving .ng-elabel{fill:var(--ink)}
/* What the link is: its sign, beside it */
.ng-mark{color:var(--mute)}
.ng-edge.moving .ng-mark{color:var(--ng-flow)}
.ng-edge.is-sel .ng-mark{color:var(--ink)}
@keyframes ng-hue{to{stroke:var(--ng-flow2)}}
@keyframes ng-glow{from{fill:color-mix(in srgb,var(--ng-flow,var(--ok)) 16%,transparent)}to{fill:color-mix(in srgb,var(--ng-flow2,var(--teal)) 30%,transparent)}}
@media (prefers-reduced-motion:reduce){.ng-node.is-busy .ng-aura,.ng-edge.moving .ng-line{animation:none}.ng-node,.ng-dot{transition:none}}
/* Edge looks (PLAN_5.3_HUB_POLISH): what the link is, drawn as a thing */
.ng-under,.ng-over{pointer-events:none}
.ng-behind rect{fill:color-mix(in srgb,var(--warn) 24%,var(--card));stroke:color-mix(in srgb,var(--warn) 60%,transparent);stroke-width:1}
.ng-behind text{font-size:10px;font-weight:700;fill:var(--warn)}
.ng-behind{transition:opacity .9s ease}
.ng-behind.gone{opacity:0;pointer-events:none}
svg.ng.dense .ng-name{font-size:11.5px}
svg.ng.dense .ng-sub{font-size:10px}
svg.ng.dense .p-cable .ng-line{stroke-width:3.4}
svg.ng.dense .ng-cord{stroke-width:6.5}
.ng-cord{fill:none;stroke:color-mix(in srgb,var(--ng-rest) 22%,var(--card3));stroke-width:8;stroke-linecap:round}
.l-cable .ng-line{stroke:var(--ng-rest);stroke-width:2.2}
.ng-plug rect{fill:var(--card3);stroke:var(--line2);stroke-width:1.2;transform-box:fill-box;transform-origin:center}
.ng-plug path{fill:none;stroke:var(--mute);stroke-width:1.2;stroke-linecap:round}
.l-wifi .ng-line{stroke:var(--ng-rest);stroke-width:1.6;stroke-dasharray:1 5;opacity:.75}
.l-ethernet .ng-line{stroke:var(--ng-rest);stroke-width:2.4}
.l-internet .ng-line{stroke:var(--ng-rest);stroke-width:2;stroke-dasharray:7 5}
.l-cut .ng-line,.l-lost .ng-line{opacity:0}
.ng-half{fill:none;stroke:var(--line2);stroke-width:1.4;stroke-linecap:round;stroke-dasharray:3 4}
.ng-cord.ng-half{stroke:color-mix(in srgb,var(--mute) 35%,var(--card3));stroke-width:6;stroke-dasharray:none}
.l-cut .ng-plug rect{fill:var(--card2);stroke:var(--line2)}
.ng-fray{fill:none;stroke:var(--warn);stroke-width:1.2;stroke-linecap:round;opacity:.7}
.l-cut .ng-elabel,.l-lost .ng-elabel{fill:var(--warn)}
svg.ng[data-lens="music"] .ng-over{opacity:.35}
/* Cues: one-shot, played by the page from core's cue list */
.ng-cue-draw{fill:none;stroke:#fff;stroke-width:4;stroke-linecap:round;stroke-dasharray:100 100;filter:drop-shadow(0 0 5px var(--ok));pointer-events:none}
.ng-cue-sweep{fill:none;stroke:color-mix(in srgb,#fff 80%,var(--ok));stroke-width:5;stroke-linecap:round;stroke-dasharray:18 118;opacity:.9;pointer-events:none}
.ng-cue-ripple{fill:none;stroke:var(--teal);stroke-width:2;transform-origin:0 0;pointer-events:none}
.ng-burst path{stroke:#ffd56b;stroke-width:1.6;stroke-linecap:round}
.ng-burst{pointer-events:none}

/* Docked node / edge inspector */
.net-ins{display:flex;flex-direction:column;gap:12px;min-width:0;padding:16px}
.net-ins-anim{animation:ins-in .22s cubic-bezier(.22,1,.36,1) both}
@keyframes ins-in{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}}
@media (prefers-reduced-motion:reduce){.net-ins-anim{animation:none}}
.net-ins-head{display:flex;align-items:center;gap:12px;min-width:0}
#nodeInspector .net-ins-head{flex-wrap:wrap}
#nodeInspector .net-ins-head>.grow{flex:1 1 220px}
.net-ins-head h2{font-size:16px;margin:0}
.net-ins-tabs{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}
.net-ins-mount:empty{display:none}
.net-ins-mount .card.flat{background:var(--card2);border:1px solid var(--line);border-radius:12px;padding:12px}
.net-ins-mount .sub-head{margin:12px 0 8px}
.net-ins-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}
.net-ins-grid.line{grid-template-columns:repeat(auto-fit,minmax(118px,1fr))}
.net-mini{padding:12px 16px}
/* On the map the facts stand beside the name, so the map gets the room. */
@media (min-width:1021px){.net-mini .net-ins-top>.stack{display:grid;grid-template-columns:minmax(300px,1fr) minmax(0,1.3fr);align-items:center}.net-mini .net-ins-top>.stack>*{margin:0}}
.hub-map .net{margin-bottom:0}
#sec-attention{margin:0 0 14px}
#sec-attention .item .t :is(b,small),#healthSetBody .item .t :is(b,small){white-space:normal}
.net-ins-kv{background:var(--card2);border:1px solid transparent;border-radius:11px;padding:9px 11px;min-width:0}
.net-ins-kv.goes{cursor:pointer;transition:border-color .15s,background .15s}
.net-ins-kv.goes:hover{border-color:var(--line2);background:var(--card3)}
.net-ins-kv .l{display:flex;align-items:center;gap:6px;font-size:11.5px;color:var(--mute)}
.net-ins-kv .l svg{width:13px;height:13px}
.net-ins-kv.charging .l svg{color:var(--ok);animation:bolt-pulse 1.3s steps(3) infinite}
.net-ins-kv .v{font-weight:600;font-size:14px;margin-top:2px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.net-ins-list{display:flex;flex-direction:column;gap:6px}
/* A device's settings in Devices (reuses .set-sect rows). */
#hubDevCtrls .dev-subcard{margin:10px 0}
#hubDevCtrls .mf-inline .mf-root{display:block}
#hubDevCtrls .mf-inline .mf-sec>.card{padding:0;border:0;border-radius:0;box-shadow:none;background:none}
#hubDevCtrls .mf-inline .opt.mf-row{margin:0;padding:10px 0;min-height:48px}
#hubDevCtrls .mf-inline .opt.mf-row::before{left:0}
#hhOthers:empty{display:none}

/* Devices: shared dev icons */
.dev-refresh{flex:none}
.dev-refresh.busy svg{animation:spin 1s linear infinite}
.dev-refresh.busy:disabled{opacity:1}
.dev-ico{width:42px;height:42px;border-radius:12px;display:grid;place-items:center;flex:none;background:var(--card2);color:var(--mute)}
.dev-ico svg{width:21px;height:21px}
.dev-ico.on{background:color-mix(in srgb,var(--ok) 15%,transparent);color:var(--ok)}
.dev-ico.mac{background:color-mix(in srgb,var(--blue) 15%,transparent);color:var(--blue)}
/* A phone taking in the catalogue: a nozzle pumps into a database. */
.dev-ico.filling{width:58px;background:color-mix(in srgb,var(--blue) 13%,transparent);color:var(--blue)}
.dev-ico.filling svg{width:50px;height:38px;overflow:visible}
.fp-liquid{fill:var(--blue);opacity:.5}
.fp-level{animation:fp-rise 3.2s cubic-bezier(.45,0,.55,1) infinite}
.fp-wave{animation:fp-slosh 1.1s linear infinite}
.fp-hose-flow{stroke-dasharray:2 4;animation:fp-flow .5s linear infinite}
.fp-drop{fill:var(--blue);animation:fp-drip .9s ease-in infinite;opacity:0}
.fp-drop.d2{animation-delay:.3s}.fp-drop.d3{animation-delay:.6s}
.fp-nozzle{transform-box:fill-box;transform-origin:100% 0;animation:fp-squeeze .9s ease-in-out infinite}
@keyframes fp-rise{0%{transform:translateY(22px)}80%,100%{transform:translateY(3px)}}
@keyframes fp-slosh{from{transform:translateX(-18px)}to{transform:translateX(0)}}
@keyframes fp-flow{to{stroke-dashoffset:-6}}
@keyframes fp-drip{0%{transform:translateY(0);opacity:0}15%{opacity:1}100%{transform:translateY(9px);opacity:0}}
@keyframes fp-squeeze{0%,100%{transform:rotate(0)}50%{transform:rotate(-3deg)}}
@media (prefers-reduced-motion:reduce){.fp-level,.fp-wave,.fp-hose-flow,.fp-drop,.fp-nozzle{animation:none}.fp-level{transform:translateY(10px)}}

/* Settings (5.3): the phone's pages in a rail, one of them open at a time */
.set-layout{display:grid;grid-template-columns:230px minmax(0,1fr);gap:28px;align-items:start}
.set-side{position:sticky;top:calc(var(--top) + 16px);display:flex;flex-direction:column;gap:12px;max-height:calc(100vh - var(--top) - 32px);overflow:auto;padding:2px}
@media (min-width:981px){body:has(.mini:not([hidden])) .set-side{max-height:calc(100vh - var(--top) - 132px)}}
.set-side input[type=search]{width:100%;padding:9px 16px;border-radius:99px}
.set-rail{display:flex;flex-direction:column;gap:2px}
.set-rail .rail-h{padding:11px 10px 3px;font-size:11px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:var(--accent)}
.set-rail a{display:flex;align-items:center;gap:10px;padding:4px 10px;border-radius:11px;color:var(--ink);text-decoration:none;font-size:13.5px;font-weight:550}
.rail-ic{--rc:var(--accent);width:27px;height:27px;border-radius:8px;display:grid;place-items:center;flex:none;color:var(--rc);background:color-mix(in srgb,var(--rc) 18%,transparent)}
.rail-ic svg{width:15px;height:15px}
.r-playback{--rc:color-mix(in srgb,var(--accent) 60%,var(--ok))} .r-haptics,.r-library{--rc:color-mix(in srgb,var(--accent) 50%,#ff7a59)}
.r-permissions,.r-updates{--rc:var(--ok)} .r-advanced,.r-about,.r-mac{--rc:var(--mute)}
.set-rail a:hover{background:var(--card)}
.set-rail a.on{color:var(--ink);background:var(--card2);box-shadow:inset 0 0 0 1px var(--line)}
.set-rail a.dim{opacity:.45}
.set-rail .count{margin-left:auto;font-size:11px;color:var(--mute)}
.set-main{min-width:0;max-width:760px}
.set-group{margin-top:0}
.set-group:not([hidden])~.set-group:not([hidden]){margin-top:30px}
.set-group>.sec-head h2{font-size:26px;font-weight:750;letter-spacing:-.025em}
.set-cards{display:flex;flex-direction:column;gap:24px}
/* Prominent dividing titles over cards whose rows run edge to edge. */
.set-cards [data-block=layout],#layBody,#layMine,#layPhone{display:flex;flex-direction:column;gap:24px}
#layMine:empty,#layPhone:empty{display:none}
.set-sect>.head{display:flex;align-items:center;gap:8px;min-height:28px;margin:4px 2px 10px}
.set-sect>.head h2{margin:0;font-size:16.5px;font-weight:700;letter-spacing:-.015em;color:var(--ink)}
.info-btn{width:26px;height:26px;padding:0;display:inline-grid;place-items:center;flex:none;color:var(--mute);border-radius:8px}
.info-btn:hover{color:var(--ink)}
.info-btn svg{width:17px;height:17px}
.info-pop{padding:9px 11px;font-size:12.5px;line-height:1.45;max-width:280px;white-space:normal}
.info-pop p{margin:5px 0 0;color:var(--mute)}
.set-sect>.card{padding:0 16px;overflow:hidden}
.set-sect :is(.opt,.fr,.fr-row,.item.loc){position:relative;margin:0 -16px;border-top:0;border-radius:0}
.set-sect :is(.opt,.fr-row,.item.loc),.set-sect .fr>summary{min-height:56px;padding:10px 16px;gap:14px;border-radius:0}
.set-sect :is(.opt,.fr,.fr-row,.item.loc)::before{content:"";position:absolute;z-index:1;left:16px;right:0;top:0;height:1px;background:var(--line);pointer-events:none}
.set-sect :is(.card,.fr-body)>:first-child::before,.set-sect :is(.card,.fr-body)>div:first-child>:first-child::before{display:none}
.set-sect .opt .t,.set-sect .fr b,.set-sect .fr-row b,.set-sect .item.loc b{font-size:14px;font-weight:600}
.set-sect .opt .x,.set-sect .fr small,.set-sect .fr-row small{font-size:12.5px;margin-top:1px}
.set-sect .opt>:not(.thumb,.switch,.seg,button,select,.btns,.mf-ctl,.fcard,.small,#shFormat){flex:1;min-width:0}
.set-sect .opt.fc-opt>div:not(.thumb,.fcard,#shFormat){flex:1 1 200px}
.set-sect :is(.opt,.fr,.fr-row) .thumb.acc,.set-sect :is(.fr,.fr-row) .thumb{width:30px;height:30px;border-radius:8px}
.set-sect .thumb.acc{background:color-mix(in srgb,var(--accent) 18%,transparent)}
.set-sect label.opt:hover,.set-sect .opt.nav:hover,.set-sect .fr>summary:hover{background:color-mix(in srgb,var(--ink) 4%,transparent)}
.opt.nav{width:calc(100% + 32px);border:0;background:none;color:var(--ink);text-align:left;font:inherit;cursor:pointer;white-space:normal}
.opt.nav:not(.act)::after{content:"";flex:none;width:7px;height:7px;border-right:2px solid var(--mute);border-bottom:2px solid var(--mute);transform:rotate(-45deg);margin:0 3px 0 2px}
.opt.act .t{color:var(--accent)}
.set-sect .opt.nav:focus-visible,.set-sect .fr>summary:focus-visible{outline:2px solid var(--accent);outline-offset:-2px}
.set-sect .fr>summary::after{margin:0 3px 0 2px}
.set-sect .fr>summary .end{color:var(--mute);font-size:13px}
.set-sect .fr[open]>summary{background:color-mix(in srgb,var(--ink) 3%,transparent)}
.set-sect .fr-body{padding:0 16px;background:color-mix(in srgb,var(--bg) 55%,var(--card));box-shadow:inset 0 1px 0 var(--line)}
.set-sect .fr-body>:not(.opt,.fr,.fr-row):first-child{padding-top:12px}
.set-sect .fr-body>:not(.opt,.fr,.fr-row):last-child{padding-bottom:14px}
.set-sect #cuBody{padding:14px 0}
.set-sect :is(#mcpBody,#pageBody,#musicAppsBody,.bk-list):not(:empty){padding:6px 0 14px;box-shadow:0 -1px 0 var(--line)}
.set-sect .mf-secret{flex-wrap:nowrap}
.set-sect .svcs{display:block;margin:0 -16px;padding:0!important}
.set-sect .svc{border:0;border-radius:0;background:none;padding:11px 16px;align-items:center;box-shadow:inset 0 -1px 0 var(--line)}
.set-sect .svc:last-child{box-shadow:none}
.set-sect .svc .t{font-size:14px} .set-sect .svc .x,.set-sect .svc .s{font-size:12.5px;margin-top:1px}
.set-sect .fr-body>[hidden]+*{padding-top:14px}
.set-sect .mf-row{align-items:center}
/* Nested device control cards inside a device's expanded fold (Streaming, Stay reachable). */
.dev-subcard{margin:10px 0;border:1px solid var(--line);border-radius:12px;background:var(--card);overflow:hidden}
.dev-subcard>.head{display:flex;align-items:center;gap:8px;padding:11px 14px 2px}
.dev-subcard>.head h3{margin:0;font-size:13px;font-weight:650;color:var(--mute)}
.dev-subcard .mf-root{display:block}
.dev-subcard .mf-sec{margin:0}
.dev-subcard .mf-sec>.card{padding:0 14px;border:0;border-radius:0;box-shadow:none;background:none}
.dev-subcard .opt.mf-row{margin:0 -14px;padding:10px 14px;min-height:48px}
.dev-subcard .opt.mf-row::before{left:14px}
.fr-body>.fr .dev-subcard{margin:4px 0 8px}
.fr-body .mf-inline .mf-root{display:block}
.fr-body .mf-inline .mf-sec>.card{padding:0;border:0;border-radius:0;box-shadow:none;background:none}
.fr-body .mf-inline .opt.mf-row{margin:0;padding:10px 0;min-height:48px}
.fr-body .mf-inline .opt.mf-row::before{left:0}
.set-sect .mf-row:has(.fcard),.set-sect .mf-row.mf-wide{align-items:stretch}
.set-sect .mf-row:has(.fcard) .mf-meta{padding-top:7px}
.set-sect .mf-meta .t{gap:2px}
.set-sect .item.loc .thumb{width:30px;height:30px;border-radius:8px}
.set-sect>.head .right{margin-left:auto}
.set-sect .set-more{margin:0 -16px;padding:13px 16px;width:calc(100% + 32px);text-align:left;box-shadow:inset 0 1px 0 var(--line);font-size:13.5px}
.set-sect .card .lf-note,.set-sect .card .notice{margin:12px 0}
.set-cards .mf-root{display:contents}
.set-cards .head .right{display:flex;gap:6px;align-items:center}
.set-on{display:flex;align-items:center;gap:8px;margin:14px 2px 0;font-size:15px;font-weight:650}
.set-on svg{width:17px;height:17px;color:var(--mute)}
.set-away{display:flex;align-items:center;gap:8px;margin:6px 2px 0;font-size:12.5px;color:var(--mute)}
.set-away svg{width:15px;height:15px;flex:none}
.mf-row{scroll-margin-top:calc(var(--top) + 20px);border-radius:10px;transition:background .4s}
.mf-row.flash,.card.flash{background:color-mix(in srgb,var(--accent) 14%,transparent)}
.svc.flash{box-shadow:inset 0 0 0 2px var(--accent)}
.set-more{display:block;margin:10px 0 0;padding:0;border:0;background:none;color:var(--mute);font-size:12.5px;font-weight:600;cursor:pointer}
.set-more:hover{color:var(--ink)}
.ac-t{display:inline-flex;gap:3px;vertical-align:-3px;margin:-5px 0 -5px 2px;padding:5px 6px;border:0;border-radius:8px;background:none;color:var(--mute);cursor:pointer}
.ac-t svg{width:14px;height:14px}
.ac-t.own{color:var(--accent)}
.ac-t:hover{background:color-mix(in srgb,var(--ink) 7%,transparent)}
.opt>.ac-c{position:absolute;z-index:2;top:0;right:0;padding:3px 5px 8px 12px;border:0;background:none;cursor:pointer}
.ac-c:hover .dd{background:var(--card3)}
.dds{display:inline-flex;flex:none}
.dd{display:grid;place-items:center;width:19px;height:19px;border-radius:50%;background:var(--card2);color:var(--ink);box-shadow:0 0 0 1.5px var(--card),inset 0 0 0 1px var(--line2)}
.dd+.dd{margin-left:-5px}
.dd svg{width:11px;height:11px}
.dds:is(.lit,.mk) .dd{background:var(--accent);color:var(--accent-ink);box-shadow:0 0 0 1.5px var(--card)}
.dds.mk{position:absolute;z-index:2;top:-6px;right:-5px;opacity:0;transform:scale(.4);transition:opacity .18s,transform .18s;pointer-events:none}
.ac-show .dds.mk{opacity:1;transform:none}
.menu-pop .mi .dds{margin-left:auto}
.menu-pop .mi .dd svg{width:11px;height:11px;color:inherit}
.icon-grid{display:grid;grid-template-columns:repeat(4,1fr);gap:6px;padding:6px}
.icon-grid button{display:grid;justify-items:center;gap:5px;padding:10px 2px 8px;border:0;border-radius:12px;background:var(--card2);color:var(--ink);cursor:pointer}
.icon-grid button:hover{filter:none;background:var(--card3)}
.icon-grid button.on{background:color-mix(in srgb,var(--accent) 20%,transparent);color:var(--accent)}
.icon-grid svg{width:20px;height:20px}
.icon-grid small{font-size:10.5px;color:var(--mute)}
.save-for{position:fixed;z-index:31;left:50%;bottom:22px;display:flex;flex-wrap:wrap;align-items:center;justify-content:center;gap:10px;width:max-content;max-width:calc(100vw - 24px);padding:9px 10px 9px 18px;
  border-radius:24px;background:var(--card);border:1px solid var(--line2);box-shadow:0 12px 40px rgba(0,0,0,.4);transform:translate(-50%,24px);opacity:0;pointer-events:none;transition:transform .24s cubic-bezier(.2,.8,.2,1),opacity .18s}
.save-for.open{transform:translate(-50%,0);opacity:1;pointer-events:auto}
.save-for span{font-size:13.5px;color:var(--mute);margin-right:6px}
.save-for button{border-radius:18px;padding:8px 16px}
.has-mini .save-for{bottom:118px}
@media (prefers-reduced-motion:reduce){.save-for,.dds.mk{transition:none}}
.acc-dots{display:flex;flex-wrap:wrap;gap:10px;padding-top:10px}
.acc-dot{position:relative;width:30px;height:30px;padding:0;border-radius:50%;border:0;background:var(--dot);cursor:pointer;box-shadow:inset 0 0 0 1px var(--line2)}
.acc-dot.on{box-shadow:0 0 0 2px var(--card),0 0 0 4px var(--dot)}
.acc-dot.own{background:conic-gradient(#ff453a,#ffd60a,#30d158,#64d2ff,#5e5ce6,#ff375f,#ff453a)}
.acc-dot.own.on{background:var(--dot)}
.acc-dot input{position:absolute;inset:0;width:100%;height:100%;opacity:0;cursor:pointer}
/* How the household's sync stands, in one line (Hub, Devices & Sync) */
.set-cards .card>.fr:first-child{border-top:0}
.syncline{display:flex;align-items:center;gap:14px;padding:14px 16px}
.syncline .t{flex:1;min-width:0}
.syncline b{display:block;font-size:15px;font-weight:650}
.syncline small{display:block;font-size:12.5px;color:var(--mute);margin-top:1px}
.sl-ic{width:36px;height:36px;border-radius:50%;display:grid;place-items:center;flex:none;--sl:var(--mute);color:var(--sl);background:color-mix(in srgb,var(--sl) 15%,transparent)}
.sl-ic svg{width:18px;height:18px}
.sl-ic.ok{--sl:var(--ok)} .sl-ic.busy{--sl:var(--accent)} .sl-ic.bad{--sl:var(--bad)}
.sl-ic.busy svg{animation:spin 1.4s linear infinite}
@media (prefers-reduced-motion:reduce){.sl-ic.busy svg{animation:none}}
mark{background:color-mix(in srgb,var(--accent) 35%,transparent);color:inherit;border-radius:3px;padding:0 1px}
@media (max-width:980px){.set-layout{grid-template-columns:minmax(0,1fr);gap:16px}.set-side{position:static;max-height:none;overflow:visible}
  .set-rail{flex-direction:row;overflow-x:auto;padding-bottom:4px}.set-rail .rail-h{display:none}.set-rail a{flex:none;white-space:nowrap}}
/* Covers (step 1e): placeholder underneath, image or 2x2 grid on top. */
.cover{position:relative;overflow:hidden;border-radius:10px;flex:none;background:var(--card3);border:1px solid var(--line)}
.cover img,.cover-grid{position:absolute;inset:0;width:100%;height:100%}
.cover img{object-fit:cover}
.cover-grid{display:grid}
.cover-grid.four{grid-template-columns:1fr 1fr;grid-template-rows:1fr 1fr}
.cover-grid.four img{position:static}
.cover-ph{position:absolute;inset:0;display:grid;place-items:center;color:rgba(255,255,255,.82);font-weight:650}
.cover{container-type:size}
.cover-ph span{font-size:42cqi;line-height:1}
.cover-ph svg{width:40%;height:40%}
.cover.artist{border-radius:50%}
.item>.cover.artist,.omni-row>.cover.artist{width:34px;height:34px}
.omni-row>.cover.artist{width:22px;height:22px;border:0}
.cover-ph.tint{background:linear-gradient(135deg,color-mix(in srgb,var(--tint) 34%,transparent),color-mix(in srgb,var(--tint) 10%,transparent));color:var(--tint)}
.tcell{display:flex;gap:10px;align-items:center;min-width:0}
.tcell>div{min-width:0}
.tcell .cover{border-radius:7px}
/* Home (step 1c) */
.eyebrow{font-size:11.5px;letter-spacing:.06em;text-transform:uppercase;color:var(--mute);font-weight:600;display:flex;align-items:center;gap:7px}
.shelf{display:grid;grid-auto-flow:column;grid-auto-columns:184px;gap:18px;overflow-x:auto;padding:2px 2px 10px;scroll-snap-type:x proximity;scrollbar-width:thin}
.stile{display:flex;flex-direction:column;gap:2px;min-width:0;scroll-snap-align:start;cursor:pointer;outline:none}
.stile-art{position:relative;margin-bottom:6px}
.stile-art .cover{width:184px;height:184px;border-radius:14px;transition:transform .15s}
.stile:hover .stile-art .cover,.stile:focus-visible .stile-art .cover{transform:translateY(-2px)}
.stile:focus-visible .stile-art .cover{outline:2px solid var(--accent);outline-offset:2px}
.stile b{font-size:13px;font-weight:600}
.stile small{font-size:11.5px;color:var(--mute)}
.stile-play{position:absolute;right:8px;bottom:8px;width:38px;height:38px;border-radius:50%;border:0;background:var(--accent);color:#000;display:grid;place-items:center;opacity:0;transform:translateY(4px);transition:opacity .15s,transform .15s;cursor:pointer;box-shadow:0 4px 12px rgba(0,0,0,.35);z-index:2}
.stile-play svg{width:16px;height:16px;fill:currentColor;stroke:none}
.stile:hover .stile-play,.stile:focus-within .stile-play{opacity:1;transform:none}
/* Listening (3.3 step 1d) */
.ls-sum{display:grid;grid-template-columns:repeat(auto-fit,minmax(190px,1fr));gap:16px}
.ls-tile{display:flex;flex-direction:column;gap:4px}
.ls-tile .big{font-size:26px;font-weight:700;line-height:1.15;letter-spacing:-.01em}
.ls-tile .up{color:var(--ok)}
.ls-split{display:flex;gap:2px;height:6px;margin-top:6px}
.ls-split i,.ls-split b{display:block;height:100%;border-radius:3px}
.ls-split i{background:var(--accent)}
.ls-split b{background:var(--line2)}
.ls-bars{position:relative;padding-top:16px}
.ls-max{position:absolute;top:0;left:0}
.ls-plot{display:flex;align-items:flex-end;gap:2px;height:var(--h,150px);border-bottom:1px solid var(--line)}
.ls-col{flex:1;min-width:0;height:100%;display:flex;align-items:flex-end;cursor:default;outline:none}
.ls-col i{display:block;width:100%;max-width:28px;margin:0 auto;border-radius:4px 4px 0 0;background:var(--accent);opacity:.85}
.ls-col i.zero{height:0}
.ls-col:hover i,.ls-col:focus-visible i{opacity:1}
.ls-col:hover,.ls-col:focus-visible{background:color-mix(in srgb,var(--ink) 5%,transparent);border-radius:4px 4px 0 0}
.ls-labels{display:flex;gap:2px;margin-top:6px}
.ls-labels span{flex:1;min-width:0;font-size:10.5px;color:var(--mute);white-space:nowrap;overflow:visible}
.ls-labels span{text-align:center}
.ls-labels span:first-child{text-align:left}
.ls-plot.few .ls-col i{max-width:56px}
.chart-tip{position:fixed;z-index:60;pointer-events:none;background:var(--card3);color:var(--ink);border:1px solid var(--line2);border-radius:8px;padding:6px 9px;font-size:12.5px;box-shadow:0 4px 16px rgba(0,0,0,.25)}
.chart-tip .small{color:var(--mute)}
.ls-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(340px,1fr));gap:16px}
.ls-grid+.card{margin-top:16px}
.ls-grid.two{grid-template-columns:repeat(2,minmax(0,1fr));align-items:start}
@media (max-width:1000px){.ls-grid.two{grid-template-columns:1fr}}
.ls-rank{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:2px}
.ls-rank li{position:relative;display:flex;align-items:center;gap:10px;padding:6px 8px;border-radius:8px;min-height:32px;cursor:pointer;isolation:isolate}
.ls-rank li::before{content:"";position:absolute;inset:0;width:var(--w,0);background:color-mix(in srgb,var(--accent) 10%,transparent);border-radius:8px;z-index:-1}
.ls-rank li:hover{background:var(--card2)}
.ls-rank li:focus-visible{outline:2px solid var(--accent);outline-offset:-2px}
.ls-n{width:16px;text-align:right;flex:none}
.ls-stat{flex:none}
.ls-meters{display:flex;flex-direction:column;gap:8px}
.ls-meter{display:grid;grid-template-columns:150px 1fr 56px;gap:10px;align-items:center}
.ls-meter .bar{height:8px;border-radius:4px;background:var(--card2);overflow:hidden}
.ls-meter .bar i{display:block;height:100%;border-radius:4px;background:var(--accent)}
.ls-meter .num{text-align:right}
.mcp-snip{border:1px solid var(--line);border-radius:10px;padding:10px 12px;margin-top:10px}
.mcp-snip pre{margin:6px 0 4px;white-space:pre-wrap;word-break:break-all;user-select:all}
.mcp-used{margin-top:12px;display:grid;gap:2px}
.bk-list{margin-top:12px;display:grid;gap:6px}
.look-links .chip{text-decoration:none;color:inherit} .look-links .chip svg{width:12px;height:12px}
.look-out:not(:empty){margin-top:10px;padding:10px 12px;border:1px solid var(--line);border-radius:10px}
.look-facts{display:grid;gap:6px;margin-top:6px} .look-fact{display:grid;grid-template-columns:auto 110px 1fr;gap:8px;align-items:baseline;font-size:13px;cursor:pointer} .look-fact span:last-child{overflow-wrap:anywhere}
.omni-field{position:relative;display:flex;align-items:center;gap:10px;width:100%;max-width:640px;margin:-6px 0 22px;padding:0 14px;border-radius:12px;
  border:1px solid var(--line2);background:var(--card2);color:var(--mute);font-size:14px;transition:border-color .15s,box-shadow .15s,background .15s}
.omni-field:hover{color:var(--ink)}
.omni-field:focus-within{border-color:var(--accent);box-shadow:0 0 0 3px var(--accent-soft);background:var(--card);color:var(--ink)}
.omni-field>svg{width:17px;height:17px;flex:none}
.omni-field input[type=search]{flex:1;min-width:0;border:0;background:none;box-shadow:none;outline:none;font:inherit;font-size:14px;color:var(--ink);padding:11px 0}
.omni-field input[type=search]::placeholder{color:var(--mute)}
.omni-field input[type=search]::-webkit-search-cancel-button{display:none}
.omni-field:focus-within>kbd{opacity:0}
kbd{font:600 11px/1 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;color:var(--mute);background:var(--card);border:1px solid var(--line2);
  border-bottom-width:2px;border-radius:6px;padding:3px 6px;margin:0 2px;transition:opacity .15s}
/* Its results, dropped down under it in place. */
.omni-drop{position:absolute;left:-1px;right:-1px;top:calc(100% + 6px);z-index:60;max-height:min(60vh,520px);background:var(--card);
  border:1px solid var(--line2);border-radius:12px;box-shadow:0 18px 48px rgba(0,0,0,.28);animation:drop .14s cubic-bezier(.2,.8,.2,1)}
@keyframes drop{from{opacity:0;transform:translateY(-4px)}to{opacity:1;transform:none}}
@media (prefers-reduced-motion:reduce){.omni-drop{animation:none}}
.sug-drop{max-height:320px;overflow:auto}
/* A recent search's completion, faint after the cursor; Tab takes it. */
.sug-ghost{position:absolute;display:flex;align-items:center;pointer-events:none;white-space:pre;overflow:hidden;color:transparent;z-index:1}
.sug-ghost .sug-typed{visibility:hidden}
.sug-ghost mark{background:color-mix(in srgb,var(--accent) 12%,transparent);color:var(--faint);border-radius:3px;padding:0 1px}
.sug-row{cursor:pointer}
.sug-x{all:unset;cursor:pointer;width:20px;height:20px;border-radius:6px;display:grid;place-items:center;color:var(--faint);font-size:15px;opacity:0}
.sug-row:hover .sug-x,.sug-row.on .sug-x{opacity:1}
.sug-x:hover{background:var(--card3);color:var(--ink)}
.omni-list{overflow:auto;padding:6px}
.omni-group{font-size:11px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:var(--faint);padding:10px 10px 4px}
.omni-row{display:flex;align-items:center;gap:10px;width:100%;padding:8px 10px;border:0;border-radius:9px;background:none;color:var(--ink);
  font:inherit;font-size:13.5px;font-weight:550;text-align:left}
.omni-row svg{width:16px;height:16px;flex:none;color:var(--mute)}
.omni-row small{color:var(--mute);font-size:12px;font-weight:500;max-width:45%}
.omni-row.on{background:var(--card2)}
.omni-row.on svg{color:var(--accent)}
.omni-none{padding:18px 12px;color:var(--mute);font-size:13px}
.fb-places{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:12px}
.fb-places .chip{cursor:pointer;color:var(--ink)}
.fb-places .chip.on{border-color:var(--accent);background:var(--accent-soft)}
.fb-crumbs{display:flex;flex-wrap:wrap;align-items:center;gap:2px;margin-bottom:8px;font-size:12.5px}
.fb-crumb{border:0;background:none;padding:3px 6px;border-radius:6px;color:var(--mute);font-weight:600}
.fb-crumb:hover{background:var(--card2);color:var(--ink)}
.fb-crumb.on{color:var(--ink)}
.fb-sep{color:var(--line2)}
.fb-go{width:100%;box-sizing:border-box;margin-bottom:10px;padding:7px 10px;border-radius:9px;border:1px solid var(--line2);background:var(--card2);color:var(--ink)}
.fb-list{display:flex;flex-direction:column;border:1px solid var(--line);border-radius:12px;overflow:hidden}
.fb-row{display:flex;align-items:center;gap:10px;width:100%;text-align:left;border:0;border-top:1px solid var(--line);border-radius:0;background:none;padding:9px 12px;font-weight:550}
.fb-row:first-child{border-top:0}
.fb-row:hover{background:var(--card2);filter:none}
.fb-row svg{flex:none;color:var(--mute)}
.fb-row .n{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.fb-row > svg:last-child:not(:first-child){transform:rotate(-90deg)}
.fb-row .s{flex:none;color:var(--mute);font-size:11.5px;font-weight:500}
.fb-row.up .n{color:var(--mute)}
.fb-row.on{background:var(--accent-soft)}
.fb-row.on svg{color:var(--accent)}
.fb-none{padding:14px 12px}

/* Metadata Studio split-pane workspace */
.meta-kpis{display:flex;gap:6px;flex-wrap:wrap;align-items:center}
/* 5.3 fixes T2: dropdown pills and the Tools tab row */
.meta-pill{max-width:260px}
.meta-pill:disabled{opacity:.5;cursor:default}
.menu-pop .mi small.cnt{margin-left:auto;padding-left:12px}
.page[data-page="tools"] .page-bar>#metaViews{flex:none}
.meta-kpi{display:inline-flex;align-items:center;gap:5px;padding:4px 10px;border-radius:999px;background:var(--card2);border:1px solid var(--line);font-size:12px;color:var(--mute)}
.meta-kpi.btn{cursor:pointer;font-weight:600}
.meta-kpi.btn:hover{border-color:var(--line2);color:var(--ink)}
.meta-kpi.btn.on{border-color:color-mix(in srgb,var(--accent) 55%,transparent);background:var(--accent-soft);color:var(--accent)}
.meta-kpi b{color:var(--ink);font-variant-numeric:tabular-nums}
.meta-kpi.btn.on b{color:inherit}
.meta-split{display:grid;grid-template-columns:minmax(0,1fr) clamp(360px,35vw,470px);gap:16px;align-items:start}
@media (max-width:1040px){.meta-split{grid-template-columns:1fr}}
.meta-list-card{padding:8px 10px;min-width:0;overflow-x:auto}
.meta-list-head{display:flex;align-items:center;gap:8px;flex-wrap:wrap;padding:6px 4px 10px;border-bottom:1px solid var(--line);margin-bottom:6px}
.meta-insp{position:sticky;top:calc(var(--top) + 60px);max-height:calc(100vh - var(--top) - 142px);overflow:auto;display:flex;flex-direction:column;gap:12px;padding:16px}
@media (max-width:1040px){.meta-insp{position:static;max-height:none}}
/* Missing details filling themselves in (5.3): on Home and on Metadata */
.card.facts{margin-bottom:12px;padding:12px 16px}
.facts .bar{margin:10px 0 6px}
.facts-top{display:flex;align-items:center;gap:12px;flex-wrap:wrap}
.facts-t{flex:1 1 260px;min-width:0}
.facts-t .ell{margin-top:1px}
.facts-sum{display:flex;justify-content:space-between;gap:4px 16px;flex-wrap:wrap}
.facts .dot{width:10px;height:10px;margin:0 3px;box-shadow:none;animation:none}
.facts .dot.wait{background:var(--warn)}
.facts-spin{width:16px;height:16px;flex:none;border-radius:50%;border:2px solid var(--line);border-top-color:var(--accent);animation:ly-spin 1.2s steps(8) infinite}
@media (prefers-reduced-motion:reduce){.facts-spin{animation-duration:4s}}
/* Metadata fits the window (5.3 fixes T1): the list and inspector scroll in place */
@media (min-width:1041px) and (min-height:620px){
  html:has(body.tools-fit[data-page="tools"]),body.tools-fit[data-page="tools"]{overflow:hidden}
  body.tools-fit[data-page="tools"] #libMeta{display:flex;flex-direction:column;min-height:0}
  body.tools-fit[data-page="tools"] #libMeta>.lib-bar,body.tools-fit[data-page="tools"] #metaFacts{flex:none}
  body.tools-fit[data-page="tools"] #metaBody{flex:1;min-height:0;display:flex;flex-direction:column;gap:12px}
  body.tools-fit[data-page="tools"] #metaBody>:not(.meta-split){flex:none;max-height:32%;overflow:auto}
  body.tools-fit[data-page="tools"] #metaBody>.card:only-child{flex:1;overflow:auto}
  body.tools-fit[data-page="tools"] .meta-split{flex:1;min-height:0;grid-template-rows:minmax(0,1fr);align-items:stretch}
  body.tools-fit[data-page="tools"] .meta-list-card{min-height:0;overflow:auto;overscroll-behavior:contain;padding-top:0}
  body.tools-fit[data-page="tools"] .meta-list-head{position:sticky;top:0;z-index:2;background:var(--card);padding-top:12px}
  body.tools-fit[data-page="tools"] .meta-insp{position:static;max-height:none;min-height:0;overscroll-behavior:contain}
}
/* Tools tabs, tidied (5.3 fixes T4) */
.upd-cols,.diag-cols{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:16px;align-items:start}
.diag-cols{grid-template-columns:minmax(0,1fr) minmax(0,1.25fr)}
@media (max-width:1040px){.upd-cols,.diag-cols{grid-template-columns:1fr}}
.upd-main,.diag-main{display:flex;flex-direction:column;gap:16px;min-width:0}
.upd-main>details.adv{margin-top:0}
.upd-line{display:flex;gap:12px;align-items:center;padding:2px 0}
.upd-line b{display:block;font-size:14px;font-weight:600}
.upd-line small{display:block;color:var(--mute);font-size:12px;margin-top:1px}
.upd-dot{width:30px;height:30px;border-radius:50%;display:grid;place-items:center;background:var(--card2);color:var(--mute);flex:none}
.upd-dot.ok{background:color-mix(in srgb,var(--ok) 16%,transparent);color:var(--ok)}
.upd-dot svg{width:15px;height:15px}
.rep-none{display:flex;gap:10px;align-items:flex-start;font-size:13px;color:var(--mute);line-height:1.45}
.rep-none svg{width:16px;height:16px;color:var(--ok);flex:none;margin-top:2px}
.rep-none b{color:var(--ink);font-weight:600}
#reviewBack{margin-right:4px}
@media (min-width:1041px) and (min-height:620px){
  body.tools-fit[data-page="tools"] #libReview{display:flex;flex-direction:column;min-height:0}
  body.tools-fit[data-page="tools"] #libReview>.card{max-height:100%;overflow:auto;overscroll-behavior:contain}
  body.tools-fit[data-page="tools"] .dev-panel{display:flex;flex-direction:column;min-height:0}
  body.tools-fit[data-page="tools"] .dev-panel>.sec{flex:1;min-height:0;display:flex;flex-direction:column;margin-top:0}
  body.tools-fit[data-page="tools"] .dev-panel>.sec>*{flex:none}
  body.tools-fit[data-page="tools"] .dev-panel>.sec>.upd-cols,
  body.tools-fit[data-page="tools"] .dev-panel>.sec>.diag-cols{flex:1;min-height:0}
  body.tools-fit[data-page="tools"] .upd-hist,
  body.tools-fit[data-page="tools"] #connCard,
  body.tools-fit[data-page="tools"] #logCard{display:flex;flex-direction:column;min-height:0}
  body.tools-fit[data-page="tools"] .upd-hist>.head,
  body.tools-fit[data-page="tools"] #connCard>.head,
  body.tools-fit[data-page="tools"] #logCard>.head{flex:none}
  body.tools-fit[data-page="tools"] .upd-cols,
  body.tools-fit[data-page="tools"] .diag-cols{grid-template-rows:minmax(0,1fr);align-items:stretch}
  body.tools-fit[data-page="tools"] .upd-main,
  body.tools-fit[data-page="tools"] .diag-main{min-height:0}
  body.tools-fit[data-page="tools"] .upd-main{overflow:auto;overscroll-behavior:contain}
  body.tools-fit[data-page="tools"] #repCard{flex:none;max-height:45%;overflow:auto}
  body.tools-fit[data-page="tools"] #connCard{flex:1}
  body.tools-fit[data-page="tools"] .upd-scroll,
  body.tools-fit[data-page="tools"] .diag-scroll,
  body.tools-fit[data-page="tools"] #log{flex:1;min-height:0;max-height:none;overflow:auto;overscroll-behavior:contain}
}
.meta-insp-head{display:flex;align-items:flex-start;justify-content:space-between;gap:10px;padding-bottom:10px;border-bottom:1px solid var(--line)}
.meta-insp-head h3{margin:0;font-size:16px;letter-spacing:-.01em;line-height:1.25}
.meta-insp-foot{display:flex;align-items:center;justify-content:space-between;gap:8px;padding-top:10px;border-top:1px solid var(--line);flex-wrap:wrap}
.meta-table tbody tr{cursor:pointer;user-select:none;-webkit-user-select:none}
.meta-table tbody tr.active td{background:color-mix(in srgb,var(--accent) 16%,transparent)}
.meta-table tbody tr.active td:first-child{box-shadow:inset 3px 0 0 var(--accent)}
.meta-table tbody tr.sel td{background:color-mix(in srgb,var(--accent) 22%,transparent)}
.meta-table td:first-child{border-radius:8px 0 0 8px}
.meta-table td:last-child{border-radius:0 8px 8px 0}
.meta-grid2{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px}
.meta-sec{display:flex;flex-direction:column;gap:8px;padding-top:8px;border-top:1px solid var(--line)}
.meta-sec>.row>svg{width:14px;height:14px;flex:none}
.meta-sec-h{display:flex;align-items:center;justify-content:space-between;gap:8px}
.meta-sec-h h4{margin:0;font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:var(--mute)}
.meta-lrc-box{border:1px solid var(--line);border-radius:10px;background:var(--card2);padding:8px;max-height:240px;overflow:auto;display:flex;flex-direction:column;gap:4px}
.meta-lrc-line{display:flex;align-items:baseline;gap:8px;padding:4px 6px;border-radius:6px;font-size:12.5px}
.meta-lrc-line.cur{background:var(--accent-soft);color:var(--ink)}
.meta-lrc-line .ts{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11px;color:var(--accent);flex:none}
.meta-aud{width:100%;height:34px}

/* Library: covers on the page itself, no boxes around them (5.3) */
.lib-stage:not([hidden]){animation:lib-stage-in .26s cubic-bezier(.22,1,.36,1) both}
@keyframes lib-stage-in{from{opacity:0;transform:translateY(8px)}to{opacity:1;transform:none}}
.lib-grid{display:grid;gap:26px 20px;grid-template-columns:repeat(auto-fill,minmax(176px,1fr));align-items:start}
.lib-tile{display:flex;flex-direction:column;gap:9px;margin:0;color:var(--ink);text-align:left;cursor:pointer;min-width:0;outline:none}
.lib-tile.anim{animation:lib-tile-in .32s cubic-bezier(.22,1,.36,1) both;animation-delay:calc(min(var(--i,0),12) * 24ms)}
@keyframes lib-tile-in{from{opacity:0;transform:translateY(10px) scale(.975)}to{opacity:1;transform:none}}
.lib-tile-art{position:relative;width:100%;aspect-ratio:1/1;border-radius:14px;overflow:hidden;background:var(--card2);
  box-shadow:0 2px 8px rgba(0,0,0,.10);transition:transform .22s cubic-bezier(.22,1,.36,1),box-shadow .22s ease}
.lib-tile:hover .lib-tile-art,.lib-tile:focus-visible .lib-tile-art{transform:translateY(-3px);box-shadow:0 12px 26px rgba(0,0,0,.24)}
.lib-tile:focus-visible .lib-tile-art{outline:2px solid var(--accent);outline-offset:2px}
.lib-tile-art .cover,.lib-tile-art .cover.artist{width:100%;height:100%;border-radius:inherit}
.lib-tile-play{position:absolute;right:10px;bottom:10px;width:40px;height:40px;border-radius:50%;border:0;background:var(--accent);color:#000;
  display:grid;place-items:center;opacity:0;transform:translateY(4px) scale(.92);
  transition:opacity .18s ease,transform .22s cubic-bezier(.22,1,.36,1),filter .15s;cursor:pointer;box-shadow:0 6px 16px rgba(0,0,0,.38);z-index:2}
.lib-tile-play svg{width:16px;height:16px;fill:currentColor;stroke:none}
.lib-tile:hover .lib-tile-play,.lib-tile:focus-visible .lib-tile-play,.lib-tile:focus-within .lib-tile-play{opacity:1;transform:none}
.lib-tile-play:hover{filter:brightness(1.08)}
.lib-tile-body{min-width:0}
.lib-tile-title{font-size:14px;font-weight:650;letter-spacing:-.01em;line-height:1.3;min-width:0}
.lib-tile-sub{font-size:12.5px;color:var(--mute);line-height:1.35;min-width:0}
.lib-more{grid-column:1/-1;display:flex;justify-content:center}
.lib-stat{display:inline-flex;align-items:center;gap:4px;padding:3px 7px;border-radius:7px;background:var(--card2);border:1px solid var(--line);
  font-size:11px;font-weight:550;color:var(--mute);font-variant-numeric:tabular-nums;line-height:1.2}
.lib-stat.ok{border-color:color-mix(in srgb,var(--ok) 40%,transparent);background:color-mix(in srgb,var(--ok) 12%,transparent);color:var(--ok)}
@media (prefers-reduced-motion:reduce){
  .lib-stage:not([hidden]),.lib-tile.anim{animation:none!important}
  .lib-tile-art,.lib-tile-play{transition:none!important}
}

/* Together (5.3 T6) */
.tg{display:grid;grid-template-columns:minmax(260px,320px) 1fr;gap:18px;align-items:start}
/* Hub home (5.3): the household graph + inspector (once the Network page), what needs a look, then friends. */
/* Hub tiles (PLAN_5.3_HUB_POLISH H3): Friends, Messages, Party, like the phone's */
.hub-tiles{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px;margin-bottom:12px}
.hub-tile{display:flex;align-items:center;gap:12px;padding:12px 14px;border-radius:14px;background:var(--card);border:1px solid var(--line);color:var(--ink);text-decoration:none;min-width:0;transition:border-color .2s,background .2s,transform .2s cubic-bezier(.22,1,.36,1)}
.hub-tile:hover{border-color:var(--line2);background:var(--card2)}
.hub-tile:active{transform:scale(.985)}
.hub-tile:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
.hub-tile-ic{position:relative;flex:none;width:40px;height:40px;border-radius:12px;display:grid;place-items:center;background:var(--card2);color:var(--ink)}
.hub-tile-ic svg{width:20px;height:20px}
.hub-tile.t-friends .hub-tile-ic{color:var(--blue);background:color-mix(in srgb,var(--blue) 13%,var(--card2))}
.hub-tile.t-messages .hub-tile-ic{color:var(--accent);background:color-mix(in srgb,var(--accent) 13%,var(--card2))}
.hub-tile.t-party .hub-tile-ic{color:var(--violet);background:color-mix(in srgb,var(--violet) 13%,var(--card2))}
.hub-live{position:absolute;top:-2px;right:-2px;width:10px;height:10px;border-radius:50%;background:var(--ok);box-shadow:0 0 0 2px var(--card)}
.hub-live::after{content:'';position:absolute;inset:0;border-radius:50%;background:var(--ok);animation:hub-ping 2s steps(8) infinite}
@keyframes hub-ping{0%{transform:scale(1);opacity:.7}100%{transform:scale(2.6);opacity:0}}
.hub-tile.live{border-color:color-mix(in srgb,var(--ok) 45%,var(--line))}
.hub-tile-txt{display:flex;flex-direction:column;min-width:0;flex:1}
.hub-tile-t{font-weight:600;font-size:14px}
.hub-tile-s{font-size:12px;color:var(--mute)}
.hub-tile.has-new .hub-tile-s{color:var(--ink)}
.hub-count{flex:none;min-width:22px;height:22px;padding:0 7px;border-radius:11px;background:var(--accent);color:var(--accent-ink);font-size:12px;font-weight:700;display:grid;place-items:center}
.hub-tile-go{flex:none;color:var(--faint,var(--mute));opacity:0;transform:translateX(-4px);transition:opacity .2s,transform .2s}
.hub-tile-go svg{width:16px;height:16px}
.hub-tile:hover .hub-tile-go,.hub-tile:focus-visible .hub-tile-go{opacity:1;transform:none}
.hub-links{display:flex;flex-wrap:wrap;gap:4px 14px;padding:2px 0 4px}
.hub-link{display:inline-flex;align-items:center;gap:6px;background:none;border:0;padding:4px 0;color:var(--mute);font:inherit;font-size:13px;cursor:pointer}
.hub-link svg{width:15px;height:15px}
.hub-link:hover{color:var(--ink)}
.hub-new{min-width:18px;height:18px;padding:0 5px;border-radius:9px;background:var(--accent);color:var(--accent-ink);font-size:11px;font-weight:700;display:inline-grid;place-items:center}
@media (max-width:760px){.hub-tiles{grid-template-columns:1fr}}
@media (prefers-reduced-motion:reduce){.hub-live::after{animation:none}.hub-tile,.hub-tile-go{transition:none}}
.hub-side{display:flex;flex-direction:column;gap:2px}
#partyWithCard{margin-top:16px}
.hub-side>div:first-child>.tg-head{padding-top:0}
/* Friends tile: rolling friend activity (5.3 fixes H6) */
.hub-tick{position:relative;display:block;height:17px;overflow:hidden;font-size:12px;color:var(--ink)}
.hub-tick-l{position:absolute;inset:0;display:flex;align-items:center;gap:6px;min-width:0}
.hub-tick-l svg{flex:none;width:12px;height:12px;color:var(--blue)}
.hub-tick-l.in{animation:hubTickIn .45s cubic-bezier(.22,1,.36,1)}
.hub-tick-l.out{animation:hubTickOut .45s cubic-bezier(.22,1,.36,1) forwards}
@keyframes hubTickIn{from{opacity:0;transform:translateY(100%)}to{opacity:1;transform:none}}
@keyframes hubTickOut{from{opacity:1;transform:none}to{opacity:0;transform:translateY(-100%)}}
@media (prefers-reduced-motion:reduce){.hub-tick-l.in,.hub-tick-l.out{animation:none}.hub-tick-l.out{display:none}}
@media (max-width:820px){.tg{grid-template-columns:1fr}}
.tg-side{display:flex;flex-direction:column;gap:2px}
.tg-head{font-size:12px;font-weight:600;color:var(--mute);text-transform:uppercase;letter-spacing:.04em;padding:14px 0 6px}
.tg-side>.tg-head:first-child,.tg-side>div:first-child>.tg-head{padding-top:0}
.tg-col{min-width:0}
.tg-row{display:flex;align-items:center;gap:8px;padding:6px 0}
.tg-chat{display:flex;align-items:center;gap:10px;padding:8px;border-radius:10px;color:inherit;text-decoration:none}
.tg-chat:hover{background:var(--card2)}
.tg-chat.on{background:var(--card2);outline:1px solid var(--line)}
.tg-av{flex:none;width:32px;height:32px;border-radius:50%;display:grid;place-items:center;background:var(--card3);font-weight:600}
.tg-av.jarvis{background:var(--accent);color:#000}
.tg-av.jarvis svg{width:18px;height:18px}
.jarvis-orb svg{width:26px;height:26px}
/* Jarvis as a chat (5.3 fixes H4): its pane fills the thread's place */
.tg-jarvis{padding:0;overflow:hidden}
.tg-jarvis>.tg-top{padding:14px 14px 10px}
.tg-jarvis>#jarvisOffline{padding:14px}
.tg-jarvis .jarvis-shell{flex:1;height:auto;min-height:0;border:0;border-radius:0}
.tg-pane{border:1px solid var(--line);border-radius:14px;padding:14px;display:flex;flex-direction:column;min-height:60vh;max-height:calc(100vh - 190px)}
html:has(body.hub-chats[data-page="hub"]),body.hub-chats[data-page="hub"]{overflow:hidden}
body.hub-chats[data-page="hub"] .content{padding-top:10px}
body.hub-chats[data-page="hub"] .tg{align-items:stretch;min-height:320px}
body.hub-chats[data-page="hub"] .tg-col{display:flex;flex-direction:column;min-height:0}
body.hub-chats[data-page="hub"] .tg-side{flex:1;overflow:auto;min-height:0;padding-right:4px}
.tg-headrow{display:flex;align-items:center;gap:10px;padding:2px 0 8px}
.tg-headrow .tg-head{padding:0}
.tg-back{display:inline-flex;align-items:center;gap:4px;height:30px;padding:0 12px 0 8px;border-radius:999px;border:1px solid var(--line);background:var(--card2);color:var(--ink);font:inherit;font-size:13px;font-weight:600;cursor:pointer;
  animation:tgBackIn .32s cubic-bezier(.2,.8,.2,1);transition:background .15s,border-color .15s,transform .15s}
.tg-back-ch{font-size:18px;line-height:1;margin-top:-2px;transition:transform .18s cubic-bezier(.2,.8,.2,1)}
.tg-back:hover{background:var(--card3);border-color:var(--line2)}
.tg-back:hover .tg-back-ch{transform:translateX(-3px)}
.tg-back:active{transform:scale(.96)}
@keyframes tgBackIn{from{opacity:0;transform:translateX(-10px)}to{opacity:1;transform:none}}
@media (prefers-reduced-motion:reduce){.tg-back,.tg-back-ch{animation:none;transition:none}}
body.hub-chats[data-page="hub"] .tg-pane{min-height:0;max-height:none;height:100%}
@media (max-width:820px){body.hub-chats[data-page="hub"] .tg{grid-template-rows:auto 1fr}body.hub-chats[data-page="hub"] .tg-side{max-height:30vh}}
.tg-top{display:flex;align-items:center;gap:10px;padding-bottom:10px;border-bottom:1px solid var(--line);flex-wrap:wrap}
.tg-name{font-size:17px;font-weight:600}
.tg-banner{margin-top:10px;padding:8px 12px;border-radius:10px;font-size:13px;background:color-mix(in srgb,var(--warn,#FF9F0A) 14%,var(--card));color:var(--ink)}
.tg-wrap{position:relative;flex:1;min-height:0;display:flex}
.tg-thread{flex:1;overflow:auto;display:flex;flex-direction:column;gap:2px;padding:10px 6px}
.tg-status{align-self:flex-end;text-align:right;font-size:11.5px;color:var(--mute);padding:3px 4px 0}
.tg-status.bad{color:var(--bad)}
.tg-day,.tg-unread{display:flex;justify-content:center;padding:10px 0 6px;position:sticky;top:0;z-index:1}
.tg-unread{position:static}
.tg-day span{font-size:11.5px;font-weight:600;color:var(--mute);background:var(--card2);padding:3px 10px;border-radius:8px;box-shadow:0 1px 2px rgba(0,0,0,.18)}
.tg-unread span{font-size:11.5px;font-weight:600;color:var(--accent);background:color-mix(in srgb,var(--accent) 14%,var(--card));padding:3px 12px;border-radius:8px;width:100%;text-align:center}
.tg-earlier{display:flex;justify-content:center;padding:4px 0 8px}
.tg-msg{max-width:72%;align-self:flex-start;display:flex;align-items:center;gap:6px}
.tg-msg.first{margin-top:6px}
.tg-msg.out{align-self:flex-end;flex-direction:row-reverse}
.tg-text{position:relative;background:var(--card2);border-radius:16px;padding:6px 10px 6px 12px;white-space:pre-wrap;overflow-wrap:anywhere;line-height:1.38;box-shadow:0 1px 1px rgba(0,0,0,.14)}
.tg-msg.out .tg-text{background:color-mix(in srgb,var(--accent) 26%,var(--card2))}
.tg-msg.first:not(.out) .tg-text{border-top-left-radius:5px}
.tg-msg.out.first .tg-text{border-top-right-radius:5px}
.tg-msg.bad .tg-text{outline:1px solid color-mix(in srgb,var(--bad) 55%,transparent)}
.tg-text a{color:var(--blue);text-decoration:underline}
.tg-meta{float:right;display:inline-flex;align-items:center;gap:3px;margin:6px 0 -3px 10px;font-size:11px;color:var(--mute);white-space:nowrap;user-select:none;font-variant-numeric:tabular-nums}
.tg-tick{display:inline-flex;align-items:center}
.tg-tick svg{width:13px;height:13px}
.tg-checks{display:inline-flex}
.tg-checks svg+svg{margin-left:-8px}
.tg-tick.delivered{color:var(--blue)}
.tg-tick.refused,.tg-tick.needs_update,.tg-tick.failed{color:var(--warn,#FF9F0A)}
.tg-last .tg-tick{vertical-align:-2px;margin-right:3px}
.tg-why{flex:none;background:none;border:0;padding:2px;color:var(--warn,#FF9F0A);cursor:pointer;display:grid;place-items:center}
.tg-why svg{width:18px;height:18px}
.tg-card{min-width:260px;white-space:normal}
.tg-card-row{display:flex;align-items:center;gap:10px}
.tg-card-ic{flex:none;width:36px;height:36px;border-radius:8px;display:grid;place-items:center;background:color-mix(in srgb,var(--ink) 8%,transparent)}
.tg-card-ic svg{width:18px;height:18px}
.tg-note{padding-top:6px;white-space:pre-wrap}
.tg-msg.new{animation:tgIn .22s cubic-bezier(.2,.8,.2,1)}
@keyframes tgIn{from{opacity:0;transform:translateY(8px) scale(.98)}to{opacity:1;transform:none}}
.tg-msg.out.new{transform-origin:bottom right}
.tg-jump{position:absolute;right:12px;bottom:10px;width:36px;height:36px;border-radius:50%;border:1px solid var(--line);background:var(--card);color:var(--ink);display:grid;place-items:center;cursor:pointer;box-shadow:0 2px 8px rgba(0,0,0,.25);animation:tgPop .18s ease-out}
.tg-jump[hidden]{display:none}
.tg-jump svg{width:18px;height:18px}
.tg-jump-n:empty{display:none}
.tg-jump-n{position:absolute;top:-6px;right:-6px;min-width:18px;height:18px;padding:0 5px;border-radius:9px;background:var(--accent);color:var(--accent-ink);font-size:11px;font-weight:700;display:grid;place-items:center}
@keyframes tgPop{from{opacity:0;transform:scale(.6)}to{opacity:1;transform:none}}
.tg-compose{display:flex;gap:8px;align-items:flex-end;padding-top:10px}
.tg-field{flex:1;display:flex;align-items:flex-end;gap:4px;background:var(--card2);border:1px solid var(--line);border-radius:22px;padding:4px 6px 4px 4px}
.tg-field:focus-within{border-color:color-mix(in srgb,var(--accent) 60%,var(--line))}
.tg-field textarea{flex:1;resize:none;min-height:32px;max-height:160px;border:0;background:transparent;outline:none;padding:7px 6px;line-height:1.35;box-shadow:none}
.tg-icbtn{flex:none;width:32px;height:32px;border-radius:50%;border:0;background:none;color:var(--mute);display:grid;place-items:center;cursor:pointer}
.tg-icbtn:hover{color:var(--ink);background:color-mix(in srgb,var(--ink) 8%,transparent)}
.tg-icbtn[hidden]{display:none}
.tg-icbtn svg{width:18px;height:18px}
.tg-send{flex:none;width:42px;height:42px;border-radius:50%;border:0;background:var(--accent);color:var(--accent-ink);display:grid;place-items:center;cursor:pointer;transform:scale(0);opacity:0;transition:transform .16s cubic-bezier(.2,.8,.2,1),opacity .16s}
.tg-send.on{transform:none;opacity:1}
.tg-send svg{width:18px;height:18px}
@media (prefers-reduced-motion:reduce){.tg-msg.new,.tg-jump{animation:none}.tg-send{transition:none}}
.tg-empty{color:var(--mute);font-size:13px;padding:24px 4px;text-align:center}
/* The first run (PLAN_ONBOARDING C2): one calm page over everything but
   sheets and dialogs (the folder picker opens above it). */
body.welcoming{overflow:hidden}
.welcome{position:fixed;inset:0;z-index:50;background:var(--bg);display:flex;justify-content:center;overflow:auto;padding:32px 24px}
.wl-frame{width:100%;max-width:560px;min-height:100%;display:flex;flex-direction:column}
.wl-top{display:flex;align-items:center;min-height:36px}
.wl-skip{margin-left:auto}
.wl-dots{display:flex;gap:6px}
.wl-dots span{width:7px;height:7px;border-radius:4px;background:var(--line2);transition:width .25s,background .25s}
.wl-dots span.past{background:var(--mute)}
.wl-dots span.on{width:22px;background:var(--ink)}
.wl-body{flex:1;display:flex;flex-direction:column;justify-content:center;padding:40px 0;animation:wlIn .3s ease-out}
.wl-body h2{font-size:30px;letter-spacing:-.02em;font-weight:700;margin:22px 0 10px;line-height:1.15}
.wl-text{color:var(--mute);font-size:15.5px;line-height:1.5;margin:0 0 26px;max-width:480px}
.wl-icon{width:56px;height:56px;border-radius:16px;display:grid;place-items:center;background:var(--accent-soft);color:var(--accent)}
.wl-icon svg{width:28px;height:28px}
.wl-ok{display:flex;align-items:center;gap:10px;margin:0 0 18px;font-size:14.5px}
.wl-ok svg{width:20px;height:20px;color:var(--ok)}
.wl-note{color:var(--mute);font-size:13px;margin-top:18px}
.wl-choices{display:grid;gap:10px;margin:0 0 6px}
.wl-choice{display:block;width:100%;text-align:left;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:12px 14px;color:var(--ink);cursor:pointer;transition:border-color .15s,background .15s}
.wl-choice:hover{border-color:var(--line2)}
.wl-choice .t{font-weight:600;font-size:14.5px}
.wl-choice .x{color:var(--mute);font-size:13px;margin-top:3px;line-height:1.4}
.wl-choice.on{border-color:var(--accent);background:var(--accent-soft)}
.wl-links{display:flex;gap:18px;margin-top:8px;flex-wrap:wrap}
.wl-links a{display:inline-flex;align-items:center;gap:6px;color:var(--ink);text-decoration:none;font-weight:600;font-size:13.5px}
.wl-links a:hover{color:var(--accent)}
.wl-links svg{width:16px;height:16px}
.wl-foot{display:flex;align-items:center;justify-content:space-between;gap:12px;padding-top:12px}
.wl-foot .btns{display:flex;gap:8px;flex-wrap:wrap;justify-content:flex-end}
.wl-foot button{font-size:13.5px;padding:9px 16px}
@keyframes wlIn{from{opacity:0;transform:translateY(6px)}to{opacity:1;transform:none}}
@media (prefers-reduced-motion:reduce){.wl-body{animation:none}.wl-dots span{transition:none}}
''';
