/// Phone health, charts, offload, and connections page module (`/js/pages/phone.js`).
const uiPagePhoneJs = r'''
import {app} from '/js/state.js';
import {
  $, get, el, sv, icon, size, compact, agoMs, dur, when, day, pctOf, fill, meter,
  badge, empty, notice, item, ver,
} from '/js/core.js';

let histDays = 30, histKey = '', histData = null, chartW = 0;

export function renderPhone(s) {
  const live = app.live;
  const h = s.health.latest;
  $('phoneBody').hidden = !h;
  fill('phoneEmpty', h ? null : el('div', {class: 'card'}, empty('phone', 'No health report yet',
    live ? live.name + ' runs a Mai An without health reports. Update it from the Updates page and its battery, storage and library show here.' : 'When the phone connects it reports its battery, storage and library here, then every 5 minutes.')));
  renderOffload(s);
  renderSessions(s);
  if (!h) { fill('phoneHeadRight'); return; }
  const d = h.device || {}, b = h.battery || {}, st = h.storage || {}, lib = h.library || {}, ap = h.app || {};
  $('phoneSub').textContent = (h.name || 'The phone') + ' · reported ' + agoMs(h.at) + (live ? '' : ' · not connected now');
  fill('phoneHeadRight', d.model ? badge((d.manufacturer && !d.model.toLowerCase().includes(d.manufacturer.toLowerCase()) ? d.manufacturer + ' ' : '') + d.model) : null, d.android ? badge('Android ' + d.android) : null);
  const tiles = [];
  if (b.level != null) {
    const sev = b.level < 15 ? 'bad' : b.level < 30 ? 'warn' : 'ok';
    tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon(b.charging ? 'bolt' : 'battery'), 'Battery'),
      el('div', {class: 'v'}, b.level + '%', el('small', {}, b.charging ? 'charging' + (b.plugged ? ' · ' + b.plugged.toUpperCase() : '') : 'on battery')),
      meter([[b.level, sev]], 'thin'),
      el('div', {class: 'd', style: 'margin-top:6px'}, [b.temp != null ? b.temp.toFixed(1) + ' °C' : null, b.health ? 'health ' + b.health : null, b.cycles != null ? b.cycles + ' cycles' : null].filter(Boolean).join(' · '))));
  }
  if (st.total) {
    const used = st.total - st.free, p = pctOf(used, st.total);
    tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('disk'), 'Storage'),
      el('div', {class: 'v'}, size(st.free), el('small', {}, 'free of ' + size(st.total))),
      meter([[p, p > 92 ? 'bad' : p > 80 ? 'warn' : '']], 'thin'),
      el('div', {class: 'd', style: 'margin-top:6px'}, Math.round(p) + '% used')));
  }
  if (d.mem_total) {
    const p = pctOf(d.mem_total - d.mem_free, d.mem_total);
    tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('chip'), 'Memory'),
      el('div', {class: 'v'}, size(d.mem_total - d.mem_free), el('small', {}, 'in use of ' + size(d.mem_total))),
      meter([[p, '']], 'thin'),
      el('div', {class: 'd', style: 'margin-top:6px'}, [size(d.mem_free) + ' available', d.power_save ? 'Battery saver on' : null, d.thermal > 1 ? 'Thermal throttling (' + d.thermal + ')' : 'Cool'].filter(Boolean).join(' · '))));
  }
  tiles.push(el('div', {class: 'tile'}, el('div', {class: 'l'}, icon('phone'), 'Software'),
    el('div', {class: 'v', style: 'font-size:19px'}, ap.version ? 'Mai An ' + ap.version.split('+')[0] : 'Mai An'),
    el('div', {class: 'd'}, ap.version ? 'build ' + (ap.version.split('+')[1] || '?') : ''),
    el('div', {class: 'd'}, ap.engine ? 'Soulseek engine ' + ver(ap.engine) : 'No Soulseek engine')));
  fill('phoneTiles', tiles);
  const t = (label, v, sub) => el('div', {class: 'tile', style: 'background:var(--card2);border:0'}, el('div', {class: 'l'}, label), el('div', {class: 'v', style: 'font-size:21px'}, v), sub ? el('div', {class: 'd'}, sub) : null);
  const an = lib.tracks ? pctOf(lib.analysed, lib.tracks) : 0;
  fill('libTiles',
    t('Tracks', compact(lib.tracks || 0)), t('Albums', compact(lib.albums || 0)), t('Artists', compact(lib.artists || 0)),
    t('Music', dur(lib.seconds || 0)), t('Playlists', String(lib.playlists || 0)), t('Played this week', compact(lib.plays_7d || 0)),
    el('div', {style: 'grid-column:1/-1'}, el('div', {class: 'row between small'}, el('span', {class: 'strong'}, 'Analysed'), el('span', {class: 'mute num'}, compact(lib.analysed || 0) + ' of ' + compact(lib.tracks || 0) + ' · ' + Math.round(an) + '%')),
      meter([[an, an >= 99 ? 'ok' : '']])));
  $('libAt').textContent = 'as of ' + agoMs(h.at);
  const f = Object.entries(lib.formats || {}).sort((a, b) => b[1] - a[1]);
  const max = f.length ? f[0][1] : 1, total = f.reduce((a, x) => a + x[1], 0);
  fill('formats', f.length ? el('div', {class: 'hbars'}, f.map(([k, n]) => {
    const tr = el('div', {class: 'track'}, el('i', {}));
    tr.firstChild.style.width = pctOf(n, max) + '%';
    return el('div', {class: 'hbar', title: n + ' ' + k.toUpperCase() + ' tracks (' + Math.round(n / total * 100) + '%)'}, el('span', {class: 'k'}, k), tr, el('span', {class: 'n'}, n.toLocaleString() + ' · ' + Math.round(n / total * 100) + '%'));
  })) : empty(null, 'No tracks', ''));
  const key = histDays + '|' + s.health.samples;
  if (key !== histKey) { histKey = key; get('/api/health/history?days=' + histDays).then(r => { histData = r.samples; drawCharts(); }); }
  else if (histData) drawCharts();
}

function drawCharts() {
  if (!histData || document.body.dataset.page !== 'phone') return;
  const pts = k => histData.filter(x => x[k] != null).map(x => ({t: x.t, v: x[k]}));
  lineChart($('chTracks'), pts('tracks'), v => Math.round(v).toLocaleString() + ' tracks', {});
  lineChart($('chFree'), pts('free'), v => size(v) + ' free', {axis: v => v <= 0 ? '0' : size(v)});
  lineChart($('chBattery'), pts('battery'), v => Math.round(v) + '%', {min0: true, max: 100, axis: v => Math.round(v) + '%'});
}

function niceAxis(v) { return v >= 1e4 ? compact(v) : Math.round(v).toLocaleString(); }

function lineChart(box, pts, fmt, opt) {
  box.replaceChildren();
  if (pts.length < 2) { box.append(el('div', {class: 'chart-empty'}, pts.length ? 'One report so far: ' + fmt(pts[0].v) : 'No reports in this range yet')); return; }
  const W = Math.max(200, box.clientWidth), Hh = 150, L = 46, R = 10, T = 12, B = 20;
  let lo = Math.min(...pts.map(p => p.v)), hi = Math.max(...pts.map(p => p.v));
  if (opt.min0) lo = 0;
  if (opt.max != null) hi = Math.max(hi, opt.max);
  if (hi === lo) { hi += 1; lo = Math.max(0, lo - 1); }
  const pad = (hi - lo) * 0.08; if (!opt.min0) lo -= pad; if (opt.max == null) hi += pad;
  const t0 = pts[0].t, t1 = pts[pts.length - 1].t;
  const x = t => L + (W - L - R) * (t1 === t0 ? 0.5 : (t - t0) / (t1 - t0));
  const y = v => T + (Hh - T - B) * (1 - (v - lo) / (hi - lo));
  const s = sv('svg', {viewBox: `0 0 ${W} ${Hh}`, preserveAspectRatio: 'none', role: 'img'});
  s.style.height = Hh + 'px';
  const g = sv('g', {class: 'grid'}), ax = sv('g', {class: 'axis'});
  for (let i = 0; i <= 2; i++) {
    const v = lo + (hi - lo) * i / 2, yy = y(v);
    g.append(sv('line', {x1: L, x2: W - R, y1: yy, y2: yy}));
    const tx = sv('text', {x: L - 8, y: yy + 3, 'text-anchor': 'end'}); tx.textContent = (opt.axis || niceAxis)(v); ax.append(tx);
  }
  for (const [tt, anchor] of [[t0, 'start'], [t1, 'end']]) { const tx = sv('text', {x: x(tt), y: Hh - 4, 'text-anchor': anchor}); tx.textContent = day(tt); ax.append(tx); }
  s.append(g, ax);
  const line = pts.map((p, i) => (i ? 'L' : 'M') + x(p.t).toFixed(1) + ' ' + y(p.v).toFixed(1)).join(' ');
  s.append(sv('path', {class: 'area', d: line + ` L ${x(t1).toFixed(1)} ${Hh - B} L ${x(t0).toFixed(1)} ${Hh - B} Z`}));
  s.append(sv('path', {class: 'line', d: line}));
  const last = pts[pts.length - 1];
  s.append(sv('circle', {class: 'pt', cx: x(last.t), cy: y(last.v), r: 4}));
  const cross = sv('line', {class: 'cross', y1: T, y2: Hh - B, visibility: 'hidden'});
  const dot = sv('circle', {class: 'pt', r: 4.5, visibility: 'hidden'});
  s.append(cross, dot);
  const hit = sv('rect', {x: L, y: 0, width: W - L - R, height: Hh, fill: 'transparent'});
  s.append(hit);
  const tip = el('div', {class: 'tip', hidden: true});
  box.append(s, tip, el('div', {class: 'tiny mute', style: 'margin-top:6px'}, 'Now: ' + fmt(last.v)));
  const show = ev => {
    const r = s.getBoundingClientRect();
    const px = (ev.clientX - r.left) / r.width * W;
    let best = pts[0];
    for (const p of pts) if (Math.abs(x(p.t) - px) < Math.abs(x(best.t) - px)) best = p;
    const cx = x(best.t), cy = y(best.v);
    cross.setAttribute('x1', cx); cross.setAttribute('x2', cx); cross.setAttribute('visibility', 'visible');
    dot.setAttribute('cx', cx); dot.setAttribute('cy', cy); dot.setAttribute('visibility', 'visible');
    tip.hidden = false; tip.replaceChildren(fmt(best.v), el('span', {}, when(best.t)));
    tip.style.left = (cx / W * r.width) + 'px'; tip.style.top = (cy / Hh * r.height) + 'px';
  };
  hit.addEventListener('mousemove', show);
  hit.addEventListener('mouseleave', () => { cross.setAttribute('visibility', 'hidden'); dot.setAttribute('visibility', 'hidden'); tip.hidden = true; });
}

function renderOffload(s) {
  const o = s.offload, out = [];
  if (!o.total) out.push(el('div', {class: 'small mute'}, 'Idle. Start “Offload to Mac” on the phone and the analysis runs here, using every core.'));
  else {
    const pct = Math.min(100, Math.round(o.done / o.total * 100)), done = o.done >= o.total;
    out.push(el('div', {class: 'row between'}, el('span', {class: 'strong', style: 'font-size:20px'}, pct + '%'), el('span', {class: 'small mute'}, o.done + ' of ' + o.total + ' tracks' + (o.active && o.rate ? ' · ' + o.rate.toFixed(1) + '/s' : ''))));
    const b = el('div', {class: 'bar' + (done ? ' ok' : ''), style: 'margin:8px 0'}, el('i', {})); b.firstChild.style.width = pct + '%'; out.push(b);
    if (o.active && o.current) out.push(el('div', {class: 'tiny mono mute ell'}, o.current));
    out.push(el('div', {class: 'grid g3', style: 'gap:8px;margin-top:10px'},
      [['from the Mac\'s cache', o.cached], ['analysed now', o.extracted], ['failed', o.failed]].map(([l, n]) => el('div', {class: 'tile', style: 'background:var(--card2);border:0;padding:9px 12px'}, el('div', {class: 'v', style: 'font-size:18px;margin:0' + (l === 'failed' && n ? ';color:var(--bad)' : '')}, String(n)), el('div', {class: 'd'}, l)))));
  }
  if (!s.ffmpeg) out.push(notice('warn', 'alert', 'ffmpeg is missing: analysis and AAC conversion are off. Install it with: brew install ffmpeg'));
  out.push(el('div', {class: 'tiny mute', style: 'margin-top:10px'}, s.cached_tracks.toLocaleString() + ' tracks analysed on this Mac so far.'));
  fill('offBody', out);
  fill('offRight', o.total ? badge(o.active ? 'Analysing' : o.done >= o.total ? 'Finished' : 'Paused', o.active ? 'acc' : o.done >= o.total ? 'ok' : '') : null);
}

function renderSessions(s) {
  const ss = s.health.sessions;
  $('connWeek').textContent = s.health.connected_7d_ms ? dur(s.health.connected_7d_ms / 1000) + ' this week' : '';
  fill('sessions', ss.length ? el('div', {class: 'list'}, ss.slice(0, 8).map(x => {
    const open = x.end == null, len = ((x.end || x.last || Date.now()) - x.start) / 1000;
    return item(open ? 'ok' : '', 'phone', x.device, when(x.start) + (open ? ' · connected now' : ' · ' + dur(len)), open ? badge('Live', 'ok') : null);
  })) : empty(null, 'No connections yet', 'Each time the phone connects it shows here.'));
}

export function initPhone() {
  window.addEventListener('resize', () => { clearTimeout(chartW); chartW = setTimeout(drawCharts, 150); });
  $('range').addEventListener('click', e => {
    const d = e.target.dataset && e.target.dataset.d; if (!d) return;
    histDays = +d;
    for (const b of $('range').children) b.classList.toggle('on', b === e.target);
    if (app.S) renderPhone(app.S);
  });
}
''';
