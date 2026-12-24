/// The party guest page (PLAN_FRIENDS F5): one file, no outside requests,
/// no cover art. Every name from the library goes in as text, never HTML.
const kPartyPage = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<title>Party</title>
<style>
:root { --bg:#f6f5f2; --card:#fff; --ink:#1c1b19; --mute:#6c6a64; --line:#dcd9d2; --acc:#3d5afe; --bad:#b3261e; }
@media (prefers-color-scheme: dark) { :root { --bg:#141413; --card:#1e1e1c; --ink:#eeece6; --mute:#9b988f; --line:#34332f; --acc:#8c9eff; --bad:#f2b8b5; } }
* { box-sizing:border-box; }
body { margin:0; font:16px/1.4 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif; background:var(--bg); color:var(--ink); }
main { max-width:560px; margin:0 auto; padding:20px 16px calc(40px + env(safe-area-inset-bottom)); }
h1 { font-size:22px; margin:0 0 2px; }
h2 { font-size:13px; text-transform:uppercase; letter-spacing:.06em; color:var(--mute); margin:24px 0 8px; font-weight:600; }
.sub { color:var(--mute); font-size:14px; }
.card { background:var(--card); border:1px solid var(--line); border-radius:14px; padding:14px; }
.title { font-weight:600; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.artist { color:var(--mute); font-size:14px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.bar { height:4px; background:var(--line); border-radius:2px; margin:12px 0 4px; overflow:hidden; }
.bar > i { display:block; height:100%; background:var(--acc); width:0; }
.times { display:flex; justify-content:space-between; color:var(--mute); font-size:12px; font-variant-numeric:tabular-nums; }
button { font:inherit; border-radius:999px; border:1px solid var(--line); background:transparent; color:var(--ink); padding:8px 16px; cursor:pointer; }
button.go { background:var(--acc); border-color:var(--acc); color:#fff; }
@media (prefers-color-scheme: dark) { button.go { color:#141413; } }
button:disabled { opacity:.45; cursor:default; }
.row { display:flex; align-items:center; gap:12px; padding:10px 0; border-bottom:1px solid var(--line); }
.row:last-child { border-bottom:0; }
.row .grow { flex:1; min-width:0; }
.tag { font-size:12px; color:var(--mute); white-space:nowrap; }
input { font:inherit; width:100%; padding:10px 14px; border-radius:999px; border:1px solid var(--line); background:var(--card); color:var(--ink); }
.skip { display:flex; align-items:center; justify-content:space-between; margin-top:12px; gap:12px; }
#msg { position:fixed; left:50%; bottom:calc(20px + env(safe-area-inset-bottom)); transform:translateX(-50%); background:var(--ink); color:var(--bg); padding:10px 16px; border-radius:12px; font-size:14px; max-width:90vw; opacity:0; transition:opacity .2s; pointer-events:none; }
#msg.on { opacity:1; }
.empty { color:var(--mute); font-size:14px; padding:6px 0; }
.over { text-align:center; padding:60px 0; }
.hide { display:none !important; }
.name { display:flex; gap:8px; margin-top:12px; }
.name input { flex:1; }
</style>
</head>
<body>
<main>
  <div id="party">
    <h1 id="host">Party</h1>
    <div class="sub" id="hi">Songs play on the host's speakers. Nothing plays on your phone.</div>
    <div class="name hide" id="nameBox"><input id="name" maxlength="32" placeholder="Your name, so the host knows who added what" autocomplete="nickname"><button class="go" id="nameGo">OK</button></div>

    <h2>Now playing</h2>
    <div class="card" id="now"><div class="empty">Nothing is playing</div></div>

    <h2>Up next</h2>
    <div class="card" id="next"><div class="empty">Nothing queued</div></div>

    <div id="addArea">
      <h2>Add a song</h2>
      <input id="q" type="search" placeholder="Search the host's music" autocomplete="off" enterkeyhint="search">
      <div class="card hide" id="found" style="margin-top:8px"></div>
    </div>

    <div id="mineArea" class="hide">
      <h2>Your songs</h2>
      <div class="card" id="mine"></div>
    </div>
  </div>
  <div id="ended" class="over hide"><h1>The party is over</h1><p class="sub">Thanks for coming.</p></div>
</main>
<div id="msg"></div>
<script>
(() => {
  const base = location.pathname.replace(/\/+$/, '');
  const $ = id => document.getElementById(id);
  const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  let guest = null;
  try { guest = localStorage.getItem('maian-party-guest'); } catch (e) {}
  if (!guest || !/^[A-Za-z0-9_-]{16,64}$/.test(guest)) {
    const b = new Uint8Array(16); crypto.getRandomValues(b);
    guest = Array.from(b, x => 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'[x & 63]).join('');
    try { localStorage.setItem('maian-party-guest', guest); } catch (e) {}
  }
  let S = null, over = false, away = false, timer = null, msgT = null;

  function say(t) { const m = $('msg'); m.textContent = t; m.classList.add('on'); clearTimeout(msgT); msgT = setTimeout(() => m.classList.remove('on'), 3500); }
  function time(ms) { const s = Math.max(0, Math.floor((ms || 0) / 1000)); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0'); }
  function end(why) { over = true; if (why) $('ended').replaceChildren(el('h1', null, why)); clearTimeout(timer); $('party').classList.add('hide'); $('ended').classList.remove('hide'); }

  async function api(path, body) {
    let r;
    try { r = await fetch(base + '/api/' + path, body ? {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({g: guest, ...body})} : {cache: 'no-store'}); }
    catch (e) { const f = new Error('Can\'t reach the party. Are you on the host\'s Wi-Fi?'); f.away = true; throw f; }
    let j = {}; try { j = await r.json(); } catch (e) {}
    if (r.status === 410 || r.status === 404) { end(); throw new Error(''); }
    if (r.status === 403 && path.startsWith('state')) { end(j.error); throw new Error(''); }
    if (!r.ok) throw new Error(j.error || 'Something went wrong');
    return j;
  }

  function songRow(s, right) {
    const row = el('div', 'row'), g = el('div', 'grow');
    g.append(el('div', 'title', s.title), el('div', 'artist', [s.artist, s.album].filter(Boolean).join(' · ')));
    row.append(g);
    if (right) row.append(right);
    return row;
  }

  function list(box, items, make, empty) {
    box.replaceChildren(...(items.length ? items.map(make) : [el('div', 'empty', empty)]));
  }

  function draw() {
    if (!S) return;
    $('host').textContent = 'Party at ' + S.host;
    const left = S.ends_at - Date.now();
    $('hi').textContent = 'Songs play on the host\'s speakers. Nothing plays on your phone.' + (left > 0 && left < 3600000 ? ' Ends in ' + Math.max(1, Math.round(left / 60000)) + ' min.' : '');
    const now = $('now');
    if (!S.now) now.replaceChildren(el('div', 'empty', 'Nothing is playing'));
    else {
      const n = S.now, bar = el('div', 'bar'), fill = el('i');
      bar.append(fill);
      if (n.dur) fill.style.width = Math.min(100, 100 * n.pos / n.dur) + '%';
      const times = el('div', 'times'); times.append(el('span', null, time(n.pos)), el('span', null, n.dur ? time(n.dur) : ''));
      const kids = [el('div', 'title', n.title), el('div', 'artist', n.artist + (n.playing ? '' : ' · paused')), bar, times];
      if (S.rules.skip && n.playing) {
        const sk = el('div', 'skip'), b = el('button', null, S.voted ? 'You voted to skip' : 'Vote to skip');
        b.disabled = S.voted;
        b.onclick = async () => { b.disabled = true; try { const r = await api('skip', {}); say(r.votes >= r.need ? 'Skipping…' : r.votes + ' of ' + r.need + ' votes to skip'); refresh(); } catch (e) { if (e.message) say(e.message); b.disabled = false; } };
        sk.append(el('span', 'tag', S.votes + ' of ' + S.need + ' votes'), b);
        kids.push(sk);
      }
      now.replaceChildren(...kids);
    }
    list($('next'), S.next, s => songRow(s, s.by ? el('span', 'tag', 'from ' + s.by) : null), 'Nothing queued');
    $('addArea').classList.toggle('hide', !S.rules.add);
    const labels = {waiting: 'Sending…', sent: 'In the queue', played: 'Played'};
    $('mineArea').classList.toggle('hide', !S.mine.length);
    list($('mine'), S.mine, s => songRow(s, el('span', 'tag', labels[s.state] || '')), '');
  }

  async function refresh() {
    clearTimeout(timer);
    try { S = await api('state?g=' + encodeURIComponent(guest)); away = false; draw(); }
    catch (e) { if (e.message && !(e.away && away)) say(e.message); away = !!e.away; }
    if (!over) timer = setTimeout(refresh, document.hidden ? 15000 : 3000);
  }

  let qt = null, seq = 0;
  $('q').addEventListener('input', () => { clearTimeout(qt); qt = setTimeout(search, 350); });
  $('q').addEventListener('keydown', e => { if (e.key === 'Enter') { clearTimeout(qt); search(); } });
  async function search() {
    const q = $('q').value.trim(), my = ++seq, box = $('found');
    if (!q) { box.classList.add('hide'); return; }
    try {
      const r = await api('search?g=' + encodeURIComponent(guest) + '&q=' + encodeURIComponent(q));
      if (my !== seq) return;
      box.classList.remove('hide');
      list(box, r.songs, s => {
        const b = el('button', 'go', 'Add');
        b.onclick = async () => { b.disabled = true; try { await api('add', {id: s.id}); b.textContent = 'Added'; say('“' + s.title + '” is on its way to the queue'); refresh(); } catch (e) { if (e.message) say(e.message); b.disabled = false; } };
        return songRow(s, b);
      }, 'No songs match');
    } catch (e) { if (e.message) say(e.message); }
  }

  let named = null;
  try { named = localStorage.getItem('maian-party-name'); } catch (e) {}
  if (named) api('hello', {name: named}).catch(() => {});
  else $('nameBox').classList.remove('hide');
  $('nameGo').onclick = async () => {
    const n = $('name').value.trim();
    if (!n) return;
    try { await api('hello', {name: n}); localStorage.setItem('maian-party-name', n); } catch (e) { if (e.message) say(e.message); return; }
    $('nameBox').classList.add('hide');
  };
  document.addEventListener('visibilitychange', () => { if (!document.hidden && !over) refresh(); });
  refresh();
})();
</script>
</body>
</html>
''';
