/// Phone health, charts, offload, and connections page module (`/js/pages/phone.js`).
const uiPagePhoneJs = r'''
import {app} from '/js/state.js';
import {
  $, get, el, sv, icon, size, compact, agoMs, dur, when, day, pctOf, fill, meter,
  badge, empty, notice, item, ver, btn, notify, nTracks,
} from '/js/core.js';
import {installHint} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {confirmAction, confirmPrompt, openSheet} from '/js/components.js';

let histDays = 30, histKey = '', histData = null, chartW = 0, chartsDrawnSig = '', phoneSig = '', offloadSig = '', sessionsSig = '', careSig = '', careIdleSig = '', upkeepSig = '', upkeepIdleSig = '';

// Library upkeep state (Phase B8)
let upkeep = null;
let upkeepLoading = false;
let upkeepLastLive = false;
let upkeepJobId = null;
let upkeepJobKind = null; // 'scan' | 'analysis'
let upkeepJobUnsub = null;
let upkeepProgress = null;

// Backup, offload controls, database & cache (Pack 4)
let care = null;
let careAt = 0;
let careLoading = false;
let careLastLive = false;
let careBusy = null; // 'backup' | job kind | 'offload'
let backupStage = '';

function uid(prefix) {
  return prefix + '_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 7);
}

export function renderPhone(s, tab = null) {
  const live = app.live;
  const h = s.health.latest;
  const showHealth = tab === 'health' || (!tab && $('phoneHealthHost') && !$('phoneHealthHost').closest('[hidden]'));
  const showCare = tab === 'care' || (!tab && $('phoneMaintHost') && !$('phoneMaintHost').closest('[hidden]'));
  const showOffload = tab === 'offload' || (!tab && $('macOffloadCard') && !$('macOffloadCard').closest('[hidden]'));
  const showDiag = tab === 'diagnostics' || (!tab && $('sessions') && !$('sessions').closest('[hidden]'));
  if (showCare) {
    renderUpkeep(s);
    renderCare(s);
  }
  if (showOffload) renderOffload(s);
  if (showDiag) renderSessions(s);
  if (!showHealth) return;
  $('phoneBody').hidden = !h;
  const emptyKey = h ? 'ok' : ('no:' + (live ? live.name : 'off'));
  if ($('phoneEmpty').dataset.sig !== emptyKey) {
    $('phoneEmpty').dataset.sig = emptyKey;
    fill('phoneEmpty', h ? null : el('div', {class: 'card'}, empty('phone', 'No health report yet',
      live ? live.name + ' runs a Mai An without health reports. Update it from the Updates page and its battery, storage and library show here.' : 'When the phone connects it reports its battery, storage and library here, then every 5 minutes.')));
  }
  if (!h) { fill('phoneHeadRight'); return; }
  const d = h.device || {}, b = h.battery || {}, st = h.storage || {}, lib = h.library || {}, ap = h.app || {};
  const nextSub = (h.name || 'The phone') + ' · reported ' + agoMs(h.at) + (live ? '' : ' · not connected now');
  if ($('phoneSub').textContent !== nextSub) $('phoneSub').textContent = nextSub;
  const nextSig = JSON.stringify([h.at, !!live, d, b, st, lib, ap]);
  if (nextSig !== phoneSig) {
    phoneSig = nextSig;
    fill('phoneHeadRight', d.model ? badge((d.manufacturer && !d.model.toLowerCase().includes(d.manufacturer.toLowerCase()) ? d.manufacturer + ' ' : '') + d.model) : null, d.android ? badge('Android ' + d.android) : null);
    const tiles = [];
    if (b.level != null) {
      const sev = (b.level < 15 ? 'bad' : b.level < 30 ? 'warn' : 'ok') + (b.charging ? ' charging' : '');
      tiles.push(el('div', {class: 'tile' + (b.charging ? ' charging' : '')}, el('div', {class: 'l'}, icon(b.charging ? 'bolt' : 'battery'), 'Battery'),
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
    const f = Object.entries(lib.formats || {}).sort((a, b) => b[1] - a[1]);
    const max = f.length ? f[0][1] : 1, total = f.reduce((a, x) => a + x[1], 0);
    fill('formats', f.length ? el('div', {class: 'hbars'}, f.map(([k, n]) => {
      const tr = el('div', {class: 'track'}, el('i', {}));
      tr.firstChild.style.width = pctOf(n, max) + '%';
      return el('div', {class: 'hbar', title: n + ' ' + k.toUpperCase() + ' tracks (' + Math.round(n / total * 100) + '%)'}, el('span', {class: 'k'}, k), tr, el('span', {class: 'n'}, n.toLocaleString() + ' · ' + Math.round(n / total * 100) + '%'));
    })) : empty(null, 'No tracks', ''));
  }
  const atText = 'as of ' + agoMs(h.at);
  if ($('libAt').textContent !== atText) $('libAt').textContent = atText;
  const key = histDays + '|' + s.health.samples;
  if (key !== histKey) { histKey = key; chartsDrawnSig = ''; get('/api/health/history?days=' + histDays).then(r => { histData = r.samples; drawCharts(); }); }
  else if (histData) drawCharts();
}

function drawCharts() {
  const chT = $('chTracks');
  if (!histData || document.body.dataset.page !== 'hub' || !chT || chT.closest('[hidden]')) return;
  const sig = histKey + '|' + chT.clientWidth;
  if (sig === chartsDrawnSig) return;
  chartsDrawnSig = sig;
  const pts = k => histData.filter(x => x[k] != null).map(x => ({t: x.t, v: x[k]}));
  lineChart(chT, pts('tracks'), v => Math.round(v).toLocaleString() + ' tracks', {});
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
  const o = s.offload, po = care && care.offload;
  const sig = JSON.stringify([o, s.ffmpeg, s.cached_tracks, careBusy, !!rpcCan(s, 'phone.offload_start'), po && [po.available, po.running, po.cancelling, po.missing, po.autoEnabled, po.automatic, po.detail]]);
  if (sig === offloadSig) return;
  offloadSig = sig;
  const out = [];
  const ctl = offloadControls(s);
  if (ctl) out.push(ctl);
  if (!o.total) out.push(el('div', {class: 'small mute'}, ctl ? 'Idle. The phone sends the tracks it hasn\'t analysed and the analysis runs here, using every core.' : 'Idle. Start “Offload to computer” on the phone and the analysis runs here, using every core.'));
  else {
    const pct = Math.min(100, Math.round(o.done / o.total * 100)), done = o.done >= o.total;
    out.push(el('div', {class: 'row between'}, el('span', {class: 'strong', style: 'font-size:20px'}, pct + '%'), el('span', {class: 'small mute'}, o.done + ' of ' + o.total + ' tracks' + (o.active && o.rate ? ' · ' + o.rate.toFixed(1) + '/s' : ''))));
    const b = el('div', {class: 'bar' + (done ? ' ok' : ''), style: 'margin:8px 0'}, el('i', {})); b.firstChild.style.width = pct + '%'; out.push(b);
    if (o.active && o.current) out.push(el('div', {class: 'tiny mono mute ell'}, o.current));
    out.push(el('div', {class: 'grid g3', style: 'gap:8px;margin-top:10px'},
      [['from the computer\'s cache', o.cached], ['analysed now', o.extracted], ['failed', o.failed]].map(([l, n]) => el('div', {class: 'tile', style: 'background:var(--card2);border:0;padding:9px 12px'}, el('div', {class: 'v', style: 'font-size:18px;margin:0' + (l === 'failed' && n ? ';color:var(--bad)' : '')}, String(n)), el('div', {class: 'd'}, l)))));
  }
  if (!s.ffmpeg) out.push(notice('warn', 'alert', 'ffmpeg is missing: analysis and AAC conversion are off. Install it with: ' + installHint('ffmpeg')));
  out.push(el('div', {class: 'tiny mute', style: 'margin-top:10px'}, s.cached_tracks.toLocaleString() + ' tracks analysed on this computer so far.'));
  fill('offBody', out);
  fill('offRight', o.total ? badge(o.active ? 'Analysing' : o.done >= o.total ? 'Finished' : 'Paused', o.active ? 'acc' : o.done >= o.total ? 'ok' : '') : null);
}

function renderSessions(s) {
  const ss = s.health.sessions;
  const week = s.health.connected_7d_ms ? dur(s.health.connected_7d_ms / 1000) + ' this week' : '';
  if ($('connWeek').textContent !== week) $('connWeek').textContent = week;
  // Links that closed within seconds (a reconnect, a network switch) are
  // folded away: they were most of the list (5.3 fixes T4).
  const lenOf = x => ((x.end || x.last || Date.now()) - x.start) / 1000;
  const shown = ss.filter(x => x.end == null || lenOf(x) >= 10).slice(0, 30);
  const blips = ss.filter(x => x.end != null && lenOf(x) < 10).length;
  const sig = week + '|' + blips + '|' + shown.map(x => `${x.device}:${x.start}:${x.end || ''}`).join(',');
  if (sig === sessionsSig) return;
  sessionsSig = sig;
  fill('sessions', shown.length ? el('div', {class: 'list'}, shown.map(x => {
    const open = x.end == null;
    return item(open ? 'ok' : '', 'phone', x.device, when(x.start) + (open ? ' · connected now' : ' · ' + dur(lenOf(x))), open ? badge('Live', 'ok') : null);
  }), blips ? el('div', {class: 'tiny mute', style: 'padding:8px 2px 0'}, blips + ' brief reconnect' + (blips === 1 ? '' : 's') + ' (under 10 s) not shown') : null)
    : empty(null, 'No connections yet', 'Each time the phone connects it shows here.'));
}

// ── Backup, offload controls, database & cache (Pack 4) ──
function renderCare(s) {
  const can = rpcCan(s, 'phone.maintenance_state');
  if (can && !careLastLive) { care = null; careAt = 0; }
  careLastLive = can;
  if (!can) {
    const msg = app.live ? app.live.name + ' needs an update to back up and clear its database from here.' : 'Connect the phone (or turn on Stay reachable) to back it up and clear its database from here.';
    if (msg !== careIdleSig) {
      careIdleSig = msg; careSig = '';
      fill('careRight');
      fill('careBody', el('div', {class: 'small mute'}, msg));
    }
    return;
  }
  careIdleSig = '';
  // Fresh enough: the offload's state changes on its own.
  if (!careLoading && (!care || Date.now() - careAt > 10000)) loadCare();
  if (care) drawCare();
  else if (careSig !== 'loading') { careSig = 'loading'; fill('careBody', el('div', {class: 'small mute'}, 'Checking the phone…')); }
}

async function loadCare() {
  if (careLoading) return;
  careLoading = true;
  try {
    care = await rpcCall('phone.maintenance_state', {}, {timeoutMs: 10000});
    careAt = Date.now();
  } catch (_) {
    careAt = Date.now();
  } finally {
    careLoading = false;
    if (document.body.dataset.page === 'hub' && app.S) { drawCare(); renderOffload(app.S); }
  }
}

function careRow(ico, title, sub, ...buttons) {
  return el('div', {class: 'care-row'}, el('div', {class: 'ico'}, icon(ico)),
    el('div', {class: 'grow'}, el('div', {class: 'strong'}, title), sub ? el('div', {class: 'tiny mute'}, sub) : null),
    el('div', {class: 'btns'}, buttons));
}

function drawCare() {
  const c = care;
  if (!c) return;
  const sig = JSON.stringify([c, careBusy, backupStage, !!rpcCan(app.S, 'phone.backup_to_mac'), !!rpcCan(app.S, 'maintenance.run')]);
  if (sig === careSig) return;
  careSig = sig;
  const b = c.backup || {}, db = c.database || {};
  const backingUp = careBusy === 'backup' || b.running;
  fill('careRight', backingUp ? badge('Backing up', 'acc') : null);
  const rows = [];
  if (b.available && rpcCan(app.S, 'phone.backup_to_mac')) {
    const go = btn(backingUp ? 'Backing up…' : 'Back up now', backupNow, 'primary', 'up');
    go.disabled = !!careBusy || b.running;
    rows.push(careRow('up', 'Back up phone to this computer', backingUp && backupStage ? backupStage : 'Library database, play history, similarity graph and settings, as one bundle saved on this computer.', go));
  }
  if (db.available && rpcCan(app.S, 'maintenance.run')) {
    const off = !!careBusy || !db.writable || db.busy;
    const job = (label, kind, cls) => { const x = btn(careBusy === kind ? 'Working…' : label, () => runCareJob(kind), cls); x.disabled = off; return x; };
    rows.push(careRow('disk', 'Database', !db.writable ? 'The library on the phone is read-only.' : db.busy ? 'Waiting for the scan or analysis on the phone to finish.' : 'Your music files are never touched.',
      job('Clear library index…', 'library_index', 'ghost danger'),
      job('Clear DSP features…', 'dsp_features', 'ghost danger'),
      job('Wipe database…', 'wipe_db', 'danger')));
    const cache = (label, kind) => { const x = btn(careBusy === kind ? 'Clearing…' : label, () => runCareJob(kind), 'ghost'); x.disabled = !!careBusy; return x; };
    rows.push(careRow('trash', 'Caches', 'Album artwork and track previews the phone keeps.',
      cache('Clear artwork cache', 'artwork_cache'),
      cache('Clear preview cache', 'preview_cache')));
  }
  fill('careBody', rows.length ? rows : el('div', {class: 'small mute'}, 'Nothing to do here on this phone.'));
}

const CARE_FALLBACK = {
  library_index: {title: 'Clear Library Index?', message: 'This will clear the index of the music files on this phone and delete every playlist, leaving configuration, history, and play counts intact.\n\nYour library is shared, so the playlists are deleted on every linked device too. The songs stay, and a scan finds the files again. Your actual music files will NOT be touched.', confirm: 'Clear Index', cancel: 'Cancel', danger: true},
  dsp_features: {title: 'Clear DSP Features?', message: 'This will purge all extracted acoustic DSP features and PCA space definitions, forcing a full recalculation/re-scan on your next sweep.\n\nYour library index will remain intact.', confirm: 'Clear DSP', cancel: 'Cancel', danger: true},
  wipe_db: {title: 'Wipe Library Database?', message: 'This will clear the search index and all metadata from the database. Your library is shared, so every song, playlist and play is deleted on every linked device too.\n\nIMPORTANT: Your music files will NOT be touched or deleted, on any device.', confirm: 'Wipe Database', cancel: 'Cancel', danger: true},
};

async function runCareJob(kind) {
  if (careBusy) return;
  // The phone asks for the database jobs, not for the caches.
  if (CARE_FALLBACK[kind] && !await confirmAction('maintenance.' + kind, {fallback: CARE_FALLBACK[kind]})) return;
  careBusy = kind;
  drawCare();
  try {
    const r = await rpcCall('maintenance.run', {kind}, {timeoutMs: 120000});
    notify(r.message || 'Done');
  } catch (e) {
    notify(e.message || 'The phone could not do that', {kind: 'problem'});
  } finally {
    careBusy = null;
    careAt = 0;
    drawCare();
    loadCare();
    if (CARE_FALLBACK[kind]) loadUpkeep(true);
  }
}

async function backupNow() {
  if (careBusy) return;
  careBusy = 'backup';
  backupStage = 'Starting…';
  const id = uid('backup');
  const unsub = app.events ? app.events.onRpcEvent(id, d => { if (d && d.stage) { backupStage = d.stage; drawCare(); } }) : null;
  drawCare();
  try {
    const r = await rpcCall('phone.backup_to_mac', {}, {timeoutMs: 600000, id});
    notify('Backup saved on the computer: ' + (r.saved || 'done'));
  } catch (e) {
    notify(e.code === 'conflict' ? 'A backup is already running on the phone' : 'Backup failed: ' + (e.message || e), {kind: 'problem'});
  } finally {
    if (unsub) unsub();
    careBusy = null;
    backupStage = '';
    careAt = 0;
    loadCare();
  }
}

/// Start, cancel and the automatic switch for the phone's DSP offload, on
/// the Analysis on this Mac card.
function offloadControls(s) {
  const po = care && care.offload;
  if (!po || !po.available || !rpcCan(s, 'phone.offload_start')) return null;
  const running = po.running || careBusy === 'offload';
  const btns = [];
  if (running) {
    const c = btn(po.cancelling ? 'Cancelling…' : 'Cancel', cancelOffload, 'ghost danger');
    c.disabled = !!po.cancelling || !po.running;
    btns.push(c);
  } else {
    const n = po.missing;
    const go = btn(n ? 'Analyse ' + nTracks(n) + ' here' : 'Analyse on this computer', startOffload, 'primary', 'bolt');
    go.disabled = !!careBusy || n === 0 || s.offload.active;
    btns.push(go);
  }
  const auto = el('input', {type: 'checkbox', checked: po.autoEnabled ? true : null, onchange: e => setAutoOffload(e.target)});
  return el('div', {style: 'margin-bottom:12px'},
    el('div', {class: 'row between', style: 'gap:12px;flex-wrap:wrap'},
      el('div', {class: 'small mute'}, running ? (po.automatic ? 'Started on its own while charging. ' : '') + (po.detail || 'Sending tracks…') : po.missing === 0 ? 'Every track on the phone is analysed.' : po.missing != null ? nTracks(po.missing) + ' on the phone need acoustic analysis.' : ''),
      el('div', {class: 'btns'}, btns)),
    el('label', {class: 'opt', style: 'border-top:0;padding:10px 0 0;cursor:pointer'},
      el('div', {}, el('div', {class: 't'}, 'Analyse on the computer automatically'), el('div', {class: 'x'}, 'While charging, with Mai An open or playing and the computer connected')),
      el('span', {class: 'switch'}, auto, el('span', {}))));
}

async function startOffload() {
  if (careBusy) return;
  careBusy = 'offload';
  renderOffload(app.S);
  try {
    let r = await rpcCall('phone.offload_start', {}, {timeoutMs: 30000});
    if (r.needsConfirm) {
      // Away from home: the phone's own cost question.
      const ok = await confirmPrompt({title: r.title, message: r.message, confirm: r.confirm || 'Start', cancel: r.cancel || 'Not now'});
      if (!ok) return;
      r = await rpcCall('phone.offload_start', {confirmed: true}, {timeoutMs: 30000});
    }
    notify(r.started ? 'Sending ' + nTracks(r.total) + ' to this computer for analysis' : (r.message || 'Nothing to analyse'));
  } catch (e) {
    notify(e.message || 'Could not start the offload', {kind: 'problem'});
  } finally {
    careBusy = null;
    careAt = 0;
    loadCare();
  }
}

async function cancelOffload() {
  try {
    await rpcCall('phone.offload_cancel', {}, {timeoutMs: 10000});
  } catch (e) {
    notify(e.message || 'Could not cancel', {kind: 'problem'});
  }
  careAt = 0;
  loadCare();
}

async function setAutoOffload(input) {
  const on = input.checked;
  try {
    const r = await rpcCall('phone.offload_auto', {on}, {timeoutMs: 10000});
    if (care && care.offload) care.offload.autoEnabled = !!r.autoEnabled;
  } catch (e) {
    input.checked = !on;
    notify(e.message || 'The phone refused that change', {kind: 'problem'});
  }
  careAt = 0;
  loadCare();
}

// ── Library upkeep (Phase B8) ──
function renderUpkeep(s) {
  const can = rpcCan(s, 'library.status');
  if (can && !upkeepLastLive) {
    upkeep = null;
  }
  upkeepLastLive = can;

  if (!can) {
    const why = app.live
      ? app.live.name + ' needs an update to run library upkeep over the live link.'
      : 'Connect the phone (or turn on Stay reachable) to rescan, remove missing files, check duplicates, and monitor analysis.';
    if (why !== upkeepIdleSig) {
      upkeepIdleSig = why; upkeepSig = '';
      fill('upkeepRight');
      fill('upkeepBody', el('div', {class: 'small mute'}, why));
    }
    return;
  }
  upkeepIdleSig = '';

  if (!upkeep && !upkeepLoading) {
    loadUpkeep();
    return;
  }
  drawUpkeep();
}

async function loadUpkeep(silent = false) {
  if (upkeepLoading) return;
  upkeepLoading = true;
  if (!silent && !upkeep) {
    fill('upkeepBody', el('div', {class: 'small mute'}, 'Checking library & analysis status on the phone…'));
  }
  try {
    upkeep = await rpcCall('library.status', {}, {timeoutMs: 10000});
  } catch (_) {
  } finally {
    upkeepLoading = false;
    if (document.body.dataset.page === 'hub') drawUpkeep();
  }
}

async function runUpkeepStream(kind, method, params, doneMsg) {
  if (upkeepJobId) return;
  const id = uid(kind);
  upkeepJobId = id;
  upkeepJobKind = kind;
  upkeepProgress = {progress: null, status: kind === 'scan' ? 'Starting scan…' : 'Starting analysis…'};
  if (app.events) {
    upkeepJobUnsub = app.events.onRpcEvent(id, data => {
      upkeepProgress = data;
      if (document.body.dataset.page === 'hub') drawUpkeep();
    });
  }
  drawUpkeep();
  try {
    const res = await rpcCall(method, params, {timeoutMs: 120000, id});
    if (res && res.status && typeof res.status === 'object') upkeep = res.status;
    else if (res && res.totalTracks != null) upkeep = res;
    notify((res && res.notice) || doneMsg);
  } catch (e) {
    if (e.code === 'cancelled') notify('Cancelled');
    else notify(e.message || 'Upkeep operation failed', {kind: 'problem'});
  } finally {
    if (upkeepJobUnsub) { upkeepJobUnsub(); upkeepJobUnsub = null; }
    upkeepJobId = null;
    upkeepJobKind = null;
    upkeepProgress = null;
    await loadUpkeep(true);
  }
}

async function openMissingSheet() {
  const sheet = openSheet({
    title: 'Missing audio files',
    subtitle: 'Checking whether indexed library files still exist on the phone.',
    body: el('div', {class: 'empty'}, icon('search'), el('b', {}, 'Checking files on the phone…')),
  });
  try {
    const res = await rpcCall('library.missing', {}, {timeoutMs: 25000});
    const tracks = res.tracks || [];
    if (!tracks.length) {
      sheet.setBody(empty('check', 'No missing files', 'Every track in the phone library exists on disk.'));
      sheet.setActions([btn('Close', () => sheet.close(), 'primary')]);
      return;
    }
    sheet.setSubtitle(nTracks(res.count) + ' no longer exist on disk.');
    sheet.setBody(el('div', {class: 'list'}, tracks.map(t =>
      item('warn', 'alert', t.title || t.path.split('/').pop(), [t.artist, t.album, t.path].filter(Boolean).join(' · ')),
    )));
    sheet.setActions([
      btn('Cancel', () => sheet.close(), 'ghost'),
      btn('Remove ' + nTracks(res.count), async () => {
        const ok = await confirmAction('library.remove_missing', {
          fallback: {
            title: 'Remove missing files?',
            message: 'Removes library entries whose audio files no longer exist on the phone.',
            confirm: 'Remove',
            cancel: 'Cancel',
            danger: true,
          },
        });
        if (!ok) return;
        try {
          const r = await rpcCall('library.remove_missing', {}, {timeoutMs: 20000});
          notify('Removed ' + nTracks(r.removed || 0) + ' missing entries');
          sheet.close();
          loadUpkeep(true);
        } catch (e) {
          notify(e.message || 'Could not remove missing entries', {kind: 'problem'});
        }
      }, 'danger', 'trash'),
    ]);
  } catch (e) {
    sheet.setBody(notice('bad', 'alert', e.message || 'Could not check missing files'));
    sheet.setActions([btn('Close', () => sheet.close(), 'ghost')]);
  }
}

async function openDuplicatesSheet() {
  const sheet = openSheet({
    title: 'Duplicate tracks',
    subtitle: 'Grouped by matching artist and title.',
    width: 'min(580px, 95vw)',
    body: el('div', {class: 'empty'}, icon('search'), el('b', {}, 'Scanning for duplicates…')),
  });
  try {
    const res = await rpcCall('library.duplicates', {}, {timeoutMs: 20000});
    const groups = res.groups || [];
    if (!groups.length) {
      sheet.setBody(empty('check', 'No duplicates found', 'Every artist + title in the phone library is unique.'));
      sheet.setActions([btn('Close', () => sheet.close(), 'primary')]);
      return;
    }
    const sel = new Set();
    // Pre-select recommended extras (non-highest quality copies)
    for (const g of groups) {
      for (const t of g.tracks) {
        if (!t.recommendedKeep) sel.add(t.path);
      }
    }
    const delBtn = btn('Delete selected (' + sel.size + ')', async () => {
      if (!sel.size) { notify('Select at least one duplicate to delete'); return; }
      const ok = await confirmAction('library.delete_duplicates', {
        vars: {count: String(sel.size)},
        fallback: {
          title: 'Delete ' + sel.size + ' duplicate files?',
          message: 'Permanently deletes the selected duplicate audio files from the phone and removes them from the library.',
          confirm: 'Delete',
          cancel: 'Cancel',
          danger: true,
        },
      });
      if (!ok) return;
      delBtn.disabled = true;
      try {
        const r = await rpcCall('library.delete_tracks', {paths: [...sel], duplicates: true}, {timeoutMs: 30000});
        const n = (r.deleted || []).length;
        const errs = (r.errors || []).length;
        notify('Deleted ' + nTracks(n) + (errs ? ' · ' + errs + ' failed' : ''), {kind: errs ? 'problem' : 'confirm'});
        sheet.close();
        loadUpkeep(true);
      } catch (e) {
        notify(e.message || 'Delete failed', {kind: 'problem'});
        delBtn.disabled = false;
      }
    }, 'danger', 'trash');

    const updateBtn = () => {
      delBtn.lastChild.textContent = 'Delete selected (' + sel.size + ')';
      delBtn.disabled = sel.size === 0;
    };

    sheet.setSubtitle(res.groupCount + ' duplicate groups (' + res.duplicateCount + ' extra files)');
    sheet.setBody(el('div', {class: 'stack'}, groups.map(g => el('div', {class: 'card flat', style: 'padding:12px'},
      el('div', {class: 'strong', style: 'margin-bottom:6px'}, (g.artist || 'Unknown') + ' — ' + (g.title || 'Unknown')),
      el('div', {class: 'list'}, g.tracks.map(t => el('label', {class: 'item', style: 'cursor:pointer;padding:6px 0'},
        el('input', {
          type: 'checkbox',
          checked: sel.has(t.path) ? true : null,
          onchange: e => { if (e.target.checked) sel.add(t.path); else sel.delete(t.path); updateBtn(); },
        }),
        el('div', {class: 't'},
          el('b', {class: 'ell'}, [t.album || 'Unknown album', t.format, t.bitrate ? Math.round(t.bitrate) + ' kbps' : null, t.size ? size(t.size) : null].filter(Boolean).join(' · ')),
          el('small', {class: 'mono ell'}, t.path),
        ),
        t.recommendedKeep ? badge('Keep', 'ok') : badge('Extra', 'warn'),
      ))),
    ))));
    sheet.setActions([btn('Cancel', () => sheet.close(), 'ghost'), delBtn]);
  } catch (e) {
    sheet.setBody(notice('bad', 'alert', e.message || 'Could not scan duplicates'));
    sheet.setActions([btn('Close', () => sheet.close(), 'ghost')]);
  }
}

function drawUpkeep() {
  const u = upkeep;
  if (!u) return;
  const sig = JSON.stringify([u, upkeepJobId, upkeepJobKind, upkeepProgress]);
  if (sig === upkeepSig) return;
  upkeepSig = sig;
  const an = u.analysis || {};
  const gr = u.graph || {};
  const busy = !!(upkeepJobId || u.scanning || an.running);
  const ratio = an.total ? pctOf(an.analysed || 0, an.total) : 0;

  fill('upkeepRight',
    an.missing > 0 ? badge(an.missing + ' unanalysed', 'warn') : (an.total > 0 ? badge('All indexed', 'ok') : null),
    btn('Refresh', () => loadUpkeep(), 'ghost', 'refresh'),
  );

  let progBox = null;
  if (upkeepJobId && upkeepProgress) {
    const p = upkeepProgress.progress;
    const indet = p == null || p < 0;
    const bar = el('div', {class: 'bar blue' + (indet ? ' indet' : ''), style: 'margin-top:8px'}, el('i', {}));
    if (!indet) bar.firstChild.style.width = Math.round(Math.min(1, Math.max(0, p)) * 100) + '%';
    progBox = el('div', {class: 'notice acc', style: 'margin-bottom:12px'},
      icon('wave'),
      el('div', {class: 'grow'},
        el('b', {}, upkeepJobKind === 'scan' ? 'Rescanning phone library…' : 'Running acoustic analysis on phone…'),
        el('div', {class: 'tiny mute'}, upkeepProgress.status || 'Working…'),
        bar,
      ),
      upkeepJobKind === 'analysis' ? btn('Cancel', () => rpcCancel(upkeepJobId), 'ghost danger') : null,
    );
  }

  const rescanBtn = btn('Rescan library', async () => {
    const ok = await confirmAction('library.rescan', {
      fallback: {
        title: 'Rescan library?',
        message: 'Scans your music folders on the phone for new, changed or moved tracks.',
        confirm: 'Rescan',
        cancel: 'Cancel',
      },
    });
    if (ok) runUpkeepStream('scan', 'library.rescan', {}, 'Library scan complete');
  }, '', 'refresh');
  rescanBtn.disabled = busy || !u.canScan;

  const missingBtn = btn('Check missing files…', openMissingSheet, '', 'alert');
  missingBtn.disabled = busy || !u.canWrite;

  const dupBtn = btn('Find duplicates…', openDuplicatesSheet, '', 'copy');
  dupBtn.disabled = busy || !u.canWrite;

  const analyseBtn = btn(an.missing > 0 ? 'Analyse ' + an.missing + ' missing' : 'Analyse missing', () =>
    runUpkeepStream('analysis', 'library.analyse', {mode: 'missing'}, 'Acoustic analysis finished'), 'primary', 'wave');
  analyseBtn.disabled = busy || !u.canWrite || !(an.missing > 0);

  const rebuildBtn = btn('Rebuild all DSP…', async () => {
    const ok = await confirmAction('library.rebuild_analysis', {
      vars: {count: String(an.total || u.totalTracks || 0)},
      fallback: {
        title: 'Rebuild Acoustic Index?',
        message: 'Purges existing DSP features and recomputes all tracks on the phone from scratch.',
        confirm: 'Rebuild All',
        cancel: 'Cancel',
        danger: true,
      },
    });
    if (ok) runUpkeepStream('analysis', 'library.analyse', {mode: 'rebuild_all'}, 'Acoustic index rebuilt');
  }, 'ghost danger');
  rebuildBtn.disabled = busy || !u.canWrite || !u.totalTracks;

  const graphBtn = btn('Rebuild graph', async () => {
    try {
      const r = await rpcCall('library.rebuild_graph', {}, {timeoutMs: 60000});
      if (r && r.status) upkeep = r.status;
      notify('Similarity graph rebuilt (' + (r.tracks || 0) + ' tracks)');
      drawUpkeep();
    } catch (e) {
      notify(e.message || 'Graph rebuild failed', {kind: 'problem'});
    }
  }, 'ghost');
  graphBtn.disabled = busy || !u.canWrite;

  fill('upkeepBody',
    progBox,
    el('div', {class: 'row between small', style: 'margin-bottom:6px'},
      el('span', {class: 'strong'}, 'Acoustic index on phone'),
      el('span', {class: 'mute num'}, (an.analysed || 0).toLocaleString() + ' / ' + (an.total || 0).toLocaleString() + ' tracks · ' + Math.round(ratio) + '%' + (gr.ready ? ' · graph ready' : '')),
    ),
    meter([[ratio, an.missing === 0 && an.total > 0 ? 'ok' : 'acc']], 'thin'),
    u.libraryFolder ? el('div', {class: 'tiny mute mono ell', style: 'margin-top:8px'}, 'Folder: ' + u.libraryFolder) : null,
    el('div', {class: 'btns', style: 'margin-top:14px'},
      rescanBtn,
      missingBtn,
      dupBtn,
      analyseBtn,
      graphBtn,
      rebuildBtn,
    ),
  );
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
