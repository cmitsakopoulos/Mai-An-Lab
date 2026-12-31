/// This household's Soulseek session as the pages see it (`/js/soulseek.js`,
/// 5.3): which device it runs on, its VPN, going online, the one sheet that
/// controls it, its wishlist, and the Downloads button's count. The Search
/// page (`page_search.dart`) draws what it finds.
const uiSoulseekJs = r'''
import {app} from '/js/state.js';
import {$, el, icon, size, mmss, btn, empty, notice, item, notify, go} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {confirmAction, confirmPrompt, openSheet} from '/js/components.js';
import {addressedActive, addressedJobs, withTakeOver} from '/js/download_jobs.js';

const SEEN_FAILED = 'maian.seenFailedDownloads';
function seenBefore() {
  try { const v = JSON.parse(localStorage.getItem(SEEN_FAILED) || '[]'); return new Set(Array.isArray(v) ? v : []); }
  catch (_) { return new Set(); }
}

export const SK = {
  // The phone's VPN as last asked: 'on' | 'off' | 'old' (phone can't say) | null
  vpn: null,
  hereVpn: null, // this computer's: 'on' | 'off' | null (not asked)
  vpnAt: 0,
  phone: null, // the phone's Soulseek, from its downloads feed
  hereLatest: null, // this computer's, from its last answer until the next state
  ranOn: null, // 'mac' | 'phone': where the search on the page ran
  stage: '', // what going online waits for
  subId: null,
  subUnsub: null,
  subPending: false,
  downloads: null,
  sheet: null,
  dismissals: new Set(),
  capPrevActive: 0,
  seenFailed: seenBefore(), // failures already looked at on Downloads
  capJustDone: false,
  capDoneTimer: null,
};

let onChange = null;
/// [fn] runs whenever what this module knows changed.
export function onSoulseek(fn) { onChange = fn; }
function changed() {
  SK.sheet?.setBody(sheetBody());
  if (app.S) drawDownloadsButtons(app.S);
  if (onChange) onChange();
}

// ── Where Soulseek runs (5.2 F9, D20/D23) ──
// This computer searches and downloads with its own Soulseek; the page goes
// through the phone when the phone is already online on it (one login per
// account), or when this computer can't (role, VPN check, engine) or has no
// VPN on and the phone may have. Results stay with the device that found
// them: their files are asked for there.
const slskHere = () => SK.hereLatest || app.S?.soulseek_here || {};
export function slskVia() {
  const here = slskHere();
  if (SK.ranOn === 'mac' && here.available) return 'mac';
  if (SK.ranOn === 'phone' && rpcCan(app.S, 'soulseek.state')) return 'phone';
  if (!here.available) return 'phone';
  if (here.connected || here.phase === 'connecting' || here.phase === 'draining') return 'mac';
  if (!rpcCan(app.S, 'soulseek.state')) return 'mac';
  if (SK.phone?.connected) return 'phone';
  return SK.hereVpn === 'off' && SK.vpn !== 'off' ? 'phone' : 'mac';
}
export const slskSt = () => slskVia() === 'mac' ? slskHere() : SK.phone;
export const unavailableHere = () => slskHere().unavailable;
const busyPhase = st => ['connecting', 'draining'].includes(st?.phase);
/// The device Soulseek would run on has no VPN on, as last asked. Soulseek
/// never connects without one.
const slskNoVpn = () => !slskSt()?.connected && !busyPhase(slskSt()) &&
  (slskVia() === 'mac' ? SK.hereVpn : SK.vpn) === 'off';
const noVpnText = () => rpcCan(app.S, 'soulseek.state')
  ? 'Soulseek only connects through a VPN, and none is on. Turn one on, on the phone or on this computer.'
  : 'Soulseek only connects through a VPN, and this computer has none on. Turn it on, or connect the phone and use its VPN.';
export function slskCan(method) {
  // Only what this computer answers: a download here goes to someone else by
  // itself, so it has no soulseek.try_else.
  if (slskVia() === 'mac') return !method.startsWith('soulseek.') || !!slskHere().can?.includes(method);
  return rpcCan(app.S, method);
}
export const slskCall = (method, params = {}, opts = {}) =>
  rpcCall(method, params, slskVia() === 'mac' ? {...opts, device: 'this'} : opts);

/// A state event came: it is newer than any answer kept here.
export function newState() { SK.hereLatest = null; }

/// Takes the session state an answer brought.
export function takeState(soulseek) {
  if (!soulseek) return;
  if (soulseek.here) { SK.hereLatest = soulseek; changed(); }
  else receiveDownloads({...SK.downloads, soulseek});
}

/// Asks this computer and the phone whether their VPNs are up (at most every
/// 30 s unless [force], as before going online).
export async function checkVpn(force) {
  if (!force && Date.now() - SK.vpnAt < 30000) return;
  SK.vpnAt = Date.now();
  const ask = (method, opts) => rpcCall(method, {}, {timeoutMs: 6000, ...opts}).then(r => r && r.vpnUp ? 'on' : 'off');
  const phone = rpcCan(app.S, 'search.vpn') ? ask('search.vpn', {}).catch(() => 'off')
    : app.S && app.S.live && app.S.live.up ? 'old' : null;
  const here = slskHere().available ? ask('soulseek.vpn', {device: 'this'}).catch(() => null) : null;
  const before = SK.vpn + '/' + SK.hereVpn;
  [SK.vpn, SK.hereVpn] = await Promise.all([phone, here]);
  if (before !== SK.vpn + '/' + SK.hereVpn) changed();
}

// ── The phone's downloads, and its Soulseek with them ──

/// Follows the phone's downloads while [wanted].
export function followPhone(wanted) {
  if (wanted && rpcCan(app.S, 'downloads.subscribe')) startSub();
  else stopSub();
}

let subWanted = false;
async function startSub() {
  subWanted = true;
  if (SK.subId || SK.subPending || !app.events) return;
  SK.subPending = true;
  try {
    const res = await rpcCall('downloads.subscribe', {}, {timeoutMs: 8000});
    if (!res || !res.sub) return;
    if (!subWanted) { rpcCancel(res.sub).catch(() => {}); return; }
    SK.subId = res.sub;
    SK.subUnsub = app.events.onRpcEvent(SK.subId, receiveDownloads);
    receiveDownloads(res.state);
  } catch (_) {} finally { SK.subPending = false; }
}

function stopSub() {
  subWanted = false;
  const id = SK.subId;
  SK.subId = null;
  if (SK.subUnsub) { SK.subUnsub(); SK.subUnsub = null; }
  if (id) rpcCancel(id).catch(() => {});
}

function receiveDownloads(data) {
  if (!data) return;
  SK.downloads = data;
  if (data.soulseek) {
    SK.phone = data.soulseek;
    const failed = new Set((data.soulseek.transfers || []).filter(transfer => transferMessage(transfer).tone === 'problem').map(transfer => transfer.id));
    for (const id of SK.dismissals) if (!failed.has(id)) SK.dismissals.delete(id);
  }
  changed();
}

export function transferMessage(transfer) {
  // Older live phones used a plain diagnostic string.
  return transfer?.say || {line: transfer?.message || transfer?.status || '', tone: transfer?.state === 'failed' ? 'problem' : 'quiet'};
}

// ── Going online and offline ──

const ASK = {
  title: 'Go online on Soulseek?',
  confirm: 'Go online',
  cancel: 'Cancel',
};

/// Goes online where Soulseek runs: the VPN first, then the question unless
/// it was just answered ([asked]). Returns {ok}, or {ok: false, why} with why
/// empty when the person said no.
export async function goOnline({asked = false} = {}) {
  if (slskSt()?.connected) return {ok: true};
  const stage = text => { SK.stage = text; changed(); };
  try {
    stage('Checking the VPN…');
    await checkVpn(true);
    if (slskNoVpn()) return {ok: false, why: noVpnText()};
    if (slskSt()?.connected) return {ok: true};
    stage('');
    const mac = slskVia() === 'mac';
    const yes = mac
      ? asked || await confirmPrompt({...ASK, message: 'Connects this computer to the Soulseek network, only through its VPN. It logs out by itself a few minutes after you stop searching, and when its downloads finish.'})
      : await confirmAction('soulseek.connect', {fallback: {...ASK,
        message: 'Connects your phone to the Soulseek network. The phone enforces the VPN check and keeps its foreground notification visible.'}});
    if (!yes) return {ok: false, why: ''};
    stage('Going online…');
    const st = await withTakeOver(extra => slskCall('soulseek.connect', extra, {timeoutMs: extra.takeOver ? 70000 : 40000}));
    if (!st) return {ok: false, why: ''};
    takeState(st);
    return {ok: true};
  } catch (e) {
    return {ok: false, why: e.message || 'Soulseek refused the connection'};
  } finally {
    stage('');
  }
}

async function goOffline() {
  try { takeState(await slskCall('soulseek.disconnect', {}, {timeoutMs: 12000})); }
  catch (e) { notify(e.message || 'Could not disconnect Soulseek', {kind: 'problem'}); }
}

async function setStayOnline(on) {
  try { takeState(await slskCall('soulseek.stay_online', {on}, {timeoutMs: 10000})); }
  catch (e) { notify(e.message || 'Could not change Stay online', {kind: 'problem'}); changed(); }
}

// ── The one Soulseek sheet, as on the phone ──

const PHASES = {online: 'Online', connecting: 'Connecting…', draining: 'Finishing downloads'};

function sheetBody() {
  const st = slskSt() || {phase: 'offline', connected: false};
  const mac = slskVia() === 'mac';
  const where = mac ? 'on this computer' : 'on the phone';
  const vpn = mac ? SK.hereVpn : SK.vpn;
  const noLogin = mac && st.enabled === false;
  const up = st.connected || busyPhase(st);
  const row = (title, text, ...end) => el('div', {class: 'opt'},
    el('div', {}, el('div', {class: 't'}, title), text ? el('div', {class: 'x'}, text) : null), el('div', {class: 'btns'}, ...end));
  const leave = to => () => { SK.sheet?.close(); go(to); };
  const shared = st.shareScanning ? 'Reading the folder…'
    : st.shareMissing ? 'The folder isn’t there now. Is its drive connected?'
    : st.shareFiles == null ? '' : st.shareFiles.toLocaleString() + (st.shareFiles === 1 ? ' song' : ' songs') + ' shared';
  const wishes = st.wishlistNewHits ? st.wishlistNewHits + ' new' : st.wishlistCount ? st.wishlistCount + ' saved' : 'Searches repeated while online';
  const problem = SK.stage ? '' : noLogin ? 'Add the household’s Soulseek login first.' : slskNoVpn() ? noVpnText() : !up && st.endedUnseen !== false && st.note || '';
  return [
    el('div', {class: 'slsk-head'}, el('span', {class: 'dot' + (st.connected ? ' on' : up ? ' warn' : '')}),
      el('div', {}, el('b', {}, (SK.stage || PHASES[st.phase] || 'Offline') + (SK.stage ? '' : ' ' + where)),
        el('div', {class: 'tiny mute'}, vpn === 'on' || st.connected ? 'VPN on' : vpn === 'off' ? 'VPN off' : 'Only connects through a VPN'))),
    problem ? notice('warn', 'alert', problem) : null,
    noLogin ? btn('Add login', leave('settings/logins'), 'primary slsk-main')
      : up ? btn('Go offline', goOffline, 'slsk-main')
      : btn(SK.stage || 'Go online', async () => {
        if (SK.stage) return;
        const r = await goOnline({asked: true});
        if (r.why) notify(r.why, {kind: 'problem'});
      }, 'primary slsk-main'),
    el('div', {class: 'card'},
      st.connected && slskCan('soulseek.stay_online') ? row('Stay online when I leave',
        st.stayOnline && st.stayOnlineUntilMs
          ? 'On until ' + new Date(st.stayOnlineUntilMs).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}) + '.'
          : mac ? 'Off: logs out a few minutes after you stop searching, or once its downloads finish.'
          : 'Off: half a minute after you leave Mai-An on the phone it disconnects, or once the files that are moving finish.',
        el('label', {class: 'switch'}, el('input', {type: 'checkbox', checked: !!st.stayOnline, 'aria-label': 'Stay online when I leave', onchange: e => setStayOnline(e.target.checked)}), el('span', {}))) : null,
      mac ? row('Shared folder', shared, btn('Change…', leave('settings/sharing'), 'ghost small')) : shared ? row('Shared folder on the phone', shared) : null,
      slskCan('soulseek.wishlist') ? row('Wishlist', wishes, btn('Open', () => { SK.sheet?.close(); openWishlist(); }, 'ghost small')) : null),
  ];
}

export function openSoulseek() {
  SK.sheet = openSheet({title: 'Soulseek', body: sheetBody(), onClose: () => { SK.sheet = null; }});
  checkVpn(true);
}

/// The status button: the one way to the sheet.
export function drawStatusButton(button) {
  const st = slskSt(), up = st?.connected || busyPhase(st);
  button.querySelector('.dot').className = 'dot' + (st?.connected ? ' on' : up || SK.stage ? ' warn' : '');
  button.querySelector('.l').textContent = SK.stage || PHASES[st?.phase] || 'Offline';
}

function capsuleProgress(activeJobs) {
  const cur = (SK.downloads?.jobs || []).find(j => j.state === 'downloading' && typeof j.percent === 'number' && j.percent >= 0);
  if (cur) return Math.max(0, Math.min(100, Math.round(cur.percent)));
  const tr = (slskSt()?.transfers || []).filter(t => t.state === 'transferring' && t.size > 0);
  if (tr.length) {
    const avg = tr.reduce((a, t) => a + Math.min(1, (t.bytes || 0) / t.size), 0) / tr.length;
    return Math.round(avg * 100);
  }
  const rem = activeJobs.filter(j => j.phase === 'transferring' && j.items?.length);
  if (rem.length) {
    let done = 0, total = 0;
    for (const j of rem) {
      total += j.items.length;
      done += (j.progress?.items || []).filter(i => i.state === 'done').length;
    }
    if (total > 0) return Math.round((done / total) * 100);
  }
  return null;
}

/// Draws every Downloads button: the way to Downloads, and what is going on there.
export function drawDownloadsButtons(s) {
  const slsk = slskSt();

  const jobs = addressedJobs();
  const localIds = new Set(jobs.map(job => job.jobId));
  const activeJobs = jobs.filter(addressedActive);
  const stateJobs = (s?.download_jobs || []).filter(job => !localIds.has(job.jobId));
  const stateActive = stateJobs.filter(job => job.phase && !['done', 'failed', 'cancelled'].includes(job.phase)).length;
  const subJobs = (SK.downloads?.jobs || []).filter(job => !localIds.has(job.jobId));
  const subIds = new Set(subJobs.map(job => job.jobId));
  // A finished job counts while Downloads lists it: cleared there, it is gone here.
  const listed = new Set((s?.download_history || []).map(rec => rec.id));
  const failures = new Set([
    ...jobs.filter(job => listed.has(job.jobId)),
    ...(slsk?.transfers || []),
    ...subJobs,
    ...stateJobs.filter(job => !subIds.has(job.jobId) && listed.has(job.jobId)),
  ].filter(it => !SK.dismissals.has(it.id) && transferMessage(it).tone === 'problem').map(it => String(it.jobId || it.id)));
  const seeFailures = () => {
    if ([...failures].every(id => SK.seenFailed.has(id))) return;
    SK.seenFailed = new Set([...failures, ...SK.seenFailed].slice(0, 200));
    try { localStorage.setItem(SEEN_FAILED, JSON.stringify([...SK.seenFailed])); } catch (_) {}
  };
  if (document.body.dataset.page === 'downloads') seeFailures();
  const unseenFailed = [...failures].filter(id => !SK.seenFailed.has(id)).length;
  const active = Math.max(
    activeJobs.length + (SK.downloads?.activeCount || 0) + (slsk?.activeCount || 0) + (slsk?.waitingCount || 0),
    stateActive,
  );

  if (SK.capPrevActive > 0 && active === 0 && !unseenFailed) {
    if (SK.capDoneTimer) clearTimeout(SK.capDoneTimer);
    SK.capJustDone = true;
    SK.capDoneTimer = setTimeout(() => {
      SK.capJustDone = false;
      SK.capDoneTimer = null;
      if (app.S) drawDownloadsButtons(app.S);
    }, 3000);
  } else if (active > 0 && SK.capJustDone) {
    if (SK.capDoneTimer) { clearTimeout(SK.capDoneTimer); SK.capDoneTimer = null; }
    SK.capJustDone = false;
  }
  SK.capPrevActive = active;

  const rightMode = active > 0 ? 'active' : unseenFailed > 0 ? 'failed' : SK.capJustDone ? 'done' : 'hidden';

  for (const dlBtn of document.querySelectorAll('.dl-row-btn')) {
    const pct = rightMode === 'active' ? capsuleProgress(activeJobs) : null;
    const badgeText = rightMode === 'active'
      ? (pct !== null ? `${active} · ${pct}%` : String(active))
      : rightMode === 'done'
      ? 'Done'
      : rightMode === 'failed'
      ? `${unseenFailed} failed`
      : '';
    for (const [c, m] of [['active', 'active'], ['ok', 'done'], ['bad', 'failed']]) dlBtn.classList.toggle(c, rightMode === m);
    const b = dlBtn.querySelector('.count');
    b.textContent = badgeText;
    b.className = 'count' + (rightMode === 'active' ? ' acc' : rightMode === 'failed' ? ' bad' : '');
    dlBtn.onclick = e => {
      e.preventDefault();
      seeFailures();
      if (SK.capDoneTimer) { clearTimeout(SK.capDoneTimer); SK.capDoneTimer = null; }
      SK.capJustDone = false;
      go('downloads');
    };
  }
}

// ── Files ──

export function fileSpecs(file) {
  return [
    file.extension ? String(file.extension).toUpperCase() : null,
    file.bitDepth && file.sampleRate ? file.bitDepth + '-bit/' + +(file.sampleRate / 1000).toFixed(1) + ' kHz' : (file.bitRate ? file.bitRate + ' kbps' : null),
    file.lengthSeconds ? mmss(file.lengthSeconds) : null,
    size(file.size),
  ].filter(Boolean);
}

// One download takes at most 100 files; a bigger folder goes in parts.
export async function soulseekDownloadFiles(username, files, extra = {}) {
  for (let i = 0; i < files.length; i += 100) {
    const res = await slskCall('soulseek.download', {username, files: files.slice(i, i + 100), ...extra}, {timeoutMs: 25000});
    takeState(res?.soulseek);
    if (!(res?.queued > 0) && !res?.jobId) throw new Error('Soulseek queued no files from ' + username + '.');
  }
}

function fileRows(peer, files) {
  return files.map(f => item(f.isLossless ? 'ok' : '', 'note', f.basename || f.filename,
    [...fileSpecs(f), peer.username, peer.hasFreeUploadSlot ? 'free slot' : 'queue ' + (peer.queueLength || 0)].join(' · '),
    btn('Download', async () => {
      try {
        await soulseekDownloadFiles(peer.username, [f]);
        notify('Queued “' + (f.basename || 'file') + '” from ' + peer.username);
        changed();
      } catch (e) { notify(e.message || 'Soulseek download refused', {kind: 'problem'}); }
    }, 'ghost', 'down')));
}

// ── Wishlist ──

async function openWishlist() {
  const input = el('input', {type: 'search', placeholder: 'An artist, album or track to watch for', 'aria-label': 'Wishlist search', style: 'flex:1'});
  const sheet = openSheet({
    title: 'Soulseek wishlist',
    subtitle: 'Saved searches repeated while Soulseek is online.',
    width: 'min(600px, 95vw)',
    body: el('div', {class: 'empty'}, icon('list'), el('b', {}, 'Loading the wishlist…')),
    actions: [btn('Close', () => sheet.close(), 'ghost')],
  });
  let W = null;
  const draw = () => {
    const terms = (W && W.terms) || [];
    sheet.setBody(el('div', {},
      el('div', {class: 'row', style: 'gap:8px;margin-bottom:12px'}, input, btn('Add', add, 'primary', 'plus')),
      terms.length
        ? el('div', {class: 'list'}, terms.map(t => item(t.newHits ? 'ok' : '', 'search', t.term,
            t.hits ? t.hits + ' match' + (t.hits === 1 ? '' : 'es') + (t.newHits ? ' · ' + t.newHits + ' new' : '') : 'No matches yet',
            t.hits ? btn('Matches', () => openHits(t.term), 'ghost', 'arrow') : null,
            btn('Remove', () => remove(t.term), 'ghost danger', 'x'))))
        : empty('search', 'Nothing on your wishlist', 'Add a search to keep looking for it while online.'),
      W ? el('div', {class: 'tiny mute', style: 'margin-top:10px'}, terms.length + ' of ' + W.max + ' searches') : null,
    ));
  };
  async function load() {
    try { W = await slskCall('soulseek.wishlist', {}, {timeoutMs: 10000}); draw(); }
    catch (e) { sheet.setBody(notice('bad', 'alert', e.message || 'Could not load the wishlist')); }
  }
  async function add() {
    const term = input.value.trim();
    if (!term) return;
    try {
      W = await slskCall('soulseek.wishlist_add', {term}, {timeoutMs: 10000});
      input.value = '';
      draw();
      notify('Added “' + term + '” to your wishlist');
    } catch (e) { notify(e.message || 'Could not add it', {kind: 'problem'}); }
  }
  async function remove(term) {
    try { W = await slskCall('soulseek.wishlist_remove', {term}, {timeoutMs: 10000}); draw(); }
    catch (e) { notify(e.message || 'Could not remove it', {kind: 'problem'}); }
  }
  async function openHits(term) {
    sheet.setTitle('Matches for “' + term + '”');
    sheet.setActions([btn('Back', () => { sheet.setTitle('Soulseek wishlist'); sheet.setActions([btn('Close', () => sheet.close(), 'ghost')]); load(); }, 'ghost', 'undo')]);
    sheet.setBody(el('div', {class: 'empty'}, icon('search'), el('b', {}, 'Loading matches…')));
    try {
      const res = await slskCall('soulseek.wishlist_hits', {term}, {timeoutMs: 10000});
      const rows = [];
      for (const r of (res && res.responses) || []) rows.push(...fileRows(r, r.files || []));
      sheet.setBody(rows.length ? el('div', {class: 'list'}, rows) : empty('search', 'No matches right now', ''));
    } catch (e) {
      sheet.setBody(notice('bad', 'alert', e.message || 'Could not load matches'));
    }
  }
  input.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); add(); } });
  load();
}

export async function saveToWishlist(query) {
  const term = query.trim();
  if (!term) return;
  try {
    await slskCall('soulseek.wishlist_add', {term}, {timeoutMs: 10000});
    notify('Added “' + term + '” to your wishlist');
  } catch (e) {
    notify(e.message || 'Could not add it', {kind: 'problem'});
  }
}
''';
