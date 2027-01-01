/// Settings → Devices, and Music on this computer (`/js/household.js`, 5.0
/// C.2–C.5): laid out as the phone's Devices & Sync page (5.3). Every device
/// is a row that opens to what can be done with it; adding one, by PIN, QR
/// code or address, is the last row. Below: what this computer keeps.
const uiHouseholdJs = r'''
import {$, el, fill, icon, btn, post, get, notify, agoMs, size, fieldError, viaOf, remote} from '/js/core.js';
import {app} from '/js/state.js';
import {confirmPrompt, openSheet, section, fold, row, renderManifestForm} from '/js/components.js';
import {stepOf} from '/js/health.js';
import {shared, deviceIcon, pickIcon, acrossSig} from '/js/across.js';
import {rpcCan} from '/js/rpc.js';
import {driveRows, drivesSig, pollPhoneDrive, phoneDrive, phoneDriveSig, phoneDriveName, songsOf} from '/js/drives.js';

let rev = null, info = null, loading = false, adding = false, devSig = null, devStructSig = null, phoneControls = null;

const opt = (title, text, ...right) => row(null, title, text, ...right);

/// A device's icon and how it is reached: green when connected; a cross when
/// not, red only for the server, since the others come and go.
const LINKS = {on: 'Connected', trouble: 'Connected, with a problem', lost: 'Not connected', away: 'Not connected'};
const devIcon = (ic, link) => el('div', {class: 'dv ' + link, role: 'img', 'aria-label': LINKS[link]}, icon(ic),
  link === 'on' ? null : el('span', {class: 'dv-m'}, link === 'trouble' ? '!' : icon('x')));

/// Called with every state: fetches again when the household changed or
/// a round started or ended.
export function renderHousehold(s, ctrls) {
  if (ctrls !== undefined) phoneControls = ctrls;
  renderLayout(s);
  drawDevices(s);
  const h = s.household || {rev: 0, busy: false};
  const key = h.rev + ':' + h.busy;
  if (key !== rev && !loading) load(key);
}

async function load(key) {
  loading = true;
  try {
    const next = await get('/api/household');
    rev = key;
    if (JSON.stringify(next) !== JSON.stringify(info)) {
      info = next;
      draw();
    }
  } catch (_) { /* next state tries again */ } finally { loading = false; }
}

/// The songs on the device [uid], "12 songs, 84 MB".
const holds = uid => { const h = ((info || {}).holds || {})[uid]; return h && h.songs ? songsOf(h.songs) + ', ' + size(h.bytes) : ''; };

const seen = iso => { const t = Date.parse(iso); return isNaN(t) ? '' : 'last seen ' + agoMs(t); };
const roleOf = (s, uid) => ((s.household || {}).devices || []).find(d => d.uid === uid)?.role;

/// This computer: its role is what the other devices go by.
function meRow(s, me) {
  const server = s.role === 'server';
  // 5.2 D17: Linux without a desktop is always the server; the switch is
  // shown, not offered.
  const seg = s.server_only ? null : el('div', {class: 'seg', role: 'group', 'aria-label': 'This computer is'},
    ...ROLES.map(([k, label]) => el('button', {class: s.role === k ? 'on' : '', 'aria-pressed': String(s.role === k), onclick: () => setRole(k, (s.layout || {}).choice)}, label)));
  const text = (ROLES.find(r => r[0] === s.role) || ROLES[0])[2] + (s.server_only ? ' It has no desktop, so it is always the server.' : '');
  return fold('me', {lead: devIcon(deviceIcon((app.S.across || {}).me, server ? 'server' : 'desktop'), 'on'), title: me.name || s.name, sub: 'This computer' + (server ? ' · the server' : '')},
    opt('This computer is', text, seg),
    opt('Address', me.addresses && me.addresses.length ? me.addresses.join(' or ') : 'No network address'),
    iconOpt((app.S.across || {}).me));
}

/// Another icon for the device [uid], where the household has it.
const iconOpt = uid => deviceIcon(uid) ? opt('Icon', 'Shown on all your devices.', btn('Change…', e => pickIcon(e.currentTarget, uid), 'ghost')) : null;

function streamSummary(fields) {
  const mode = fields.find(f => f.key === 'companion.stream_songs');
  if (!mode) return '';
  const opt = (mode.options || []).find(o => String(o.value) === String(mode.value));
  return (opt && opt.label) || String(mode.value || '');
}

function phoneRow(s, d) {
  const c = (s.clients || []).find(c => c.device_id === 'uid:' + d.uid) || (s.clients || []).find(c => c.name === d.name);
  const up = c && app.live && app.live.name === c.name;
  const away = !up && s.away && s.away.device === d.name ? s.away : null;
  const ctrls = up ? phoneControls : null;
  const streamNode = ctrls && ctrls.streaming.length
    ? fold('dev-' + d.uid + '-streaming', {title: 'Streaming', sub: streamSummary(ctrls.streaming)},
        el('div', {class: 'mf-inline'}, renderManifestForm([{title: null, fields: ctrls.streaming}], {
          busyKeys: ctrls.busyKeys, rowIds: true, onAction: ctrls.onAction, onChange: ctrls.onChange,
        })))
    : null;
  const reachNode = ctrls && ctrls.reachable.length
    ? el('div', {class: 'dev-subcard'},
        el('div', {class: 'head'}, el('h3', {}, 'Stay reachable')),
        renderManifestForm([{title: null, fields: ctrls.reachable}], {
          busyKeys: ctrls.busyKeys, rowIds: true, onAction: ctrls.onAction, onChange: ctrls.onChange,
        }))
    : null;
  return fold('dev-' + d.uid, {lead: devIcon(deviceIcon(d.uid, 'phone'), up ? 'on' : 'away'), title: d.name || 'Phone',
    sub: [up ? 'Connected' : 'Not connected', stepOf(d.uid) || (up ? '' : seen(d.seen)), holds(d.uid)].filter(Boolean).join(' · ')},
    away ? opt(away.title, away.detail) : null,
    up ? opt('Reached over', viaOf(c)) : null,
    c && c.app_version ? opt('Mai An', 'Version ' + c.app_version.replace('+', ' (') + (c.app_version.includes('+') ? ')' : '')) : null,
    iconOpt(d.uid),
    streamNode,
    reachNode,
    forgetOpt(() => forgetHere({id: d.id, uid: d.uid, name: d.name || 'this device'})));
}

function computerRow(s, c) {
  const server = (roleOf(s, c.uid) || c.role) === 'server';
  const link = !c.error ? 'on' : c.refused ? 'trouble' : server ? 'lost' : 'away';
  const synced = c.synced ? 'Synced ' + agoMs(c.synced) : 'Not synced yet';
  return fold('dev-' + c.uid, {lead: devIcon(deviceIcon(c.uid, server ? 'server' : 'desktop'), link), title: c.name,
    sub: (server ? 'The server · ' : '') + (c.running ? 'Syncing…' : c.error ? (c.refused ? 'Needs pairing again' : 'Not connected') + (c.synced ? ' · synced ' + agoMs(c.synced) : '') : (c.away ? 'Away from home · ' : '') + synced)},
    c.error ? opt(c.refused ? 'It no longer knows this computer' : 'Could not reach it', c.error) : null,
    holds(c.uid) ? opt('Songs on it', holds(c.uid)) : null,
    opt('Library', synced + (c.in || c.out ? ' · ' + (c.in || 0) + ' in, ' + (c.out || 0) + ' out' : ''), btn('Sync now', syncNow, 'ghost', 'refresh')),
    c.away ? opt('Encrypted link', 'On another network. The connection is encrypted.') : opt('Address', c.address),
    iconOpt(c.uid),
    forgetOpt(() => forgetComputer(c)));
}

const forgetOpt = run => opt('Forget this device', 'It can’t connect until it is paired again. Your library stays.', btn('Forget…', run, 'danger'));

/// How a device this computer has no link with gets one (5.3 H2).
const waitsOn = d => d.kind === 'phone' ? 'connects by itself when it is next on your network'
  : d.joining ? 'connects by itself when both are on'
  : (d.can || []).includes('joins') ? 'connects by itself soon'
  : 'has an older version: update it, or add it with its PIN';

/// A device paired with another computer, or gone quiet.
const otherRow = d => opt(d.name || 'Device', (d.kind === 'phone' ? 'Phone' : 'Computer') + ' · ' + waitsOn(d) + (d.seen ? ' · last heard of ' + agoMs(d.seen) : ''),
  btn('Forget…', () => forgetHere({uid: d.uid, name: d.name || 'this device'}), 'ghost'));

function addForm() {
  const address = el('input', {type: 'text', placeholder: 'Address, like 192.168.1.20', 'aria-label': 'Address of the other computer', autocomplete: 'off', style: 'flex:1;min-width:180px'});
  const pin = el('input', {type: 'text', placeholder: 'PIN', 'aria-label': 'Its PIN', inputmode: 'numeric', autocomplete: 'off', maxlength: '12', style: 'width:90px'});
  let row;
  const go = btn('Pair', async () => {
    if (adding) return;
    const missing = [address, pin].filter(i => !i.value.trim());
    if (missing.length) { fieldError(missing, 'Type its address and PIN', row); return; }
    adding = true; go.disabled = true; go.lastChild.textContent = 'Pairing…';
    try {
      const r = await post('/api/household/add', {address: address.value, pin: pin.value});
      if (r._ok) { info = r; address.value = pin.value = ''; notify('Paired: the library syncs now'); }
    } finally { adding = false; go.disabled = false; go.lastChild.textContent = 'Pair'; draw(); }
  }, '', 'plus');
  pin.addEventListener('keydown', e => { if (e.key === 'Enter') go.click(); });
  row = el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, address, pin, go);
  return [el('div', {class: 'small mute', style: 'padding-bottom:10px'}, 'Its address and PIN are on that computer, in Settings → Devices & Sync → Add a device.'), row,
    el('div', {class: 'tiny mute', style: 'padding-top:10px'}, 'Is it somewhere else? Pair it with your phone there, and it connects here by itself.')];
}

/// The devices' steps are read with the library's health (health.js).
export function stepsChanged() { if (app.S) drawDevices(app.S); }

function draw() {
  devSig = null;
  devStructSig = null;
  if (app.S) {
    drawDevices(app.S);
    renderLayout(app.S);
  }
}

/// Structural-only snapshot of [info] (excludes volatile `seen` / `synced`
/// timestamps so Devices never tears down open folds on background pings).
function stableInfo(i) {
  if (!i) return null;
  return {
    me: i.me && {name: i.me.name, addresses: i.me.addresses, pin_paused: i.me.pin_paused},
    holds: i.holds,
    devices: (i.devices || []).map(d => ({id: d.id, uid: d.uid, name: d.name, kind: d.kind})),
    computers: (i.computers || []).map(c => ({uid: c.uid, name: c.name, role: c.role, address: c.address, away: c.away, running: c.running, error: c.error, refused: c.refused, in: c.in, out: c.out})),
    others: (i.others || []).map(o => ({uid: o.uid, name: o.name, kind: o.kind, joining: o.joining, can: o.can})),
  };
}

/// Redrawn only when something it shows changed; relative times update in
/// place without tearing down open folds.
function drawDevices(s) {
  if (!info || !$('hhBody')) return;
  if (!$('hhAdd').childElementCount) fill('hhAdd', ...addForm());
  const me = info.me || {}, cs = info.computers || [], ds = (info.devices || []).filter(d => d.kind !== 'computer'), others = info.others || [];
  const live = app.live;
  // Strip volatile RTT (" · 14 ms") from remote.path so pings never rebuild #hhBody.
  const remoteKind = s.remote && s.remote.connected ? String(s.remote.path || '').split(' · ')[0] : '';
  const structSig = acrossSig() + JSON.stringify([
    stableInfo(info), s.role, s.server_only,
    live && [live.name, live.ip, live.app_version],
    remoteKind, s.away && s.away.title, (s.layout || {}).choice,
    ((s.household || {}).devices || []).map(d => d.uid + d.role),
    phoneControls ? phoneControls.sig : '',
  ]);
  const subSig = JSON.stringify([ds.map(d => stepOf(d.uid)), Math.floor(Date.now() / 60000)]);
  const sig = structSig + '|' + subSig;
  if (sig === devSig) return;
  devSig = sig;
  fill('pinPaused', me.pin_paused || null);
  $('pinPaused').hidden = !me.pin_paused;
  // If only relative timestamps or sync steps changed, patch subtitles in
  // place so open folds never close, flicker, or re-animate.
  if (structSig === devStructSig && $('hhBody').childElementCount) {
    for (const d of ds) {
      const c = (s.clients || []).find(x => x.device_id === 'uid:' + d.uid) || (s.clients || []).find(x => x.name === d.name);
      const up = c && app.live && app.live.name === c.name;
      const small = document.querySelector('#set-dev-' + CSS.escape(d.uid) + ' > summary .t small');
      if (small) small.textContent = [up ? 'Connected' : 'Not connected', stepOf(d.uid) || (up ? '' : seen(d.seen)), holds(d.uid)].filter(Boolean).join(' · ');
    }
    for (const c of cs) {
      const server = (roleOf(s, c.uid) || c.role) === 'server';
      const synced = c.synced ? 'Synced ' + agoMs(c.synced) : 'Not synced yet';
      const small = document.querySelector('#set-dev-' + CSS.escape(c.uid) + ' > summary .t small');
      if (small) small.textContent = (server ? 'The server · ' : '') + (c.running ? 'Syncing…' : c.error ? (c.refused ? 'Needs pairing again' : 'Not connected') + (c.synced ? ' · synced ' + agoMs(c.synced) : '') : (c.away ? 'Away from home · ' : '') + synced);
    }
    return;
  }
  devStructSig = structSig;
  const servers = cs.filter(c => (roleOf(s, c.uid) || c.role) === 'server');
  fill('hhBody',
    meRow(s, me),
    ...servers.map(c => computerRow(s, c)),
    ...ds.map(d => phoneRow(s, d)),
    ...cs.filter(c => !servers.includes(c)).map(c => computerRow(s, c)),
    others.length ? fold('others', {ic: 'people', title: 'Not linked yet', sub: 'Your devices that haven’t met this computer', right: String(others.length)}, ...others.map(otherRow)) : null);
}

let asked = null;

/// Whether a sync asked for on this page is still going on.
export const syncAsked = () => asked != null;

/// A sync with every device now, and how it went, in words. Asked again
/// while it runs, it is the same one.
export function syncNow() {
  return asked ||= (async () => {
    try {
      const r = await post('/api/household/sync');
      if (r._ok) { notify(r.said); if (info) { info = r; draw(); } }
    } catch (_) {
      notify('Couldn’t ask for a sync. Try again.', {kind: 'problem'});
    } finally { asked = null; }
  })();
}

/// Asks, then forgets a device in the whole household: by its key here
/// ([id]), or by its catalogue id ([uid]). [only]: songs nothing else holds,
/// as the household said when it isn't given.
/// The household as it is now, or null when nothing was done.
export async function forgetDevice({id, uid, name, only}) {
  only ??= info?.only_here?.[uid];
  const ok = await confirmPrompt({
    title: 'Forget ' + name + '?',
    message: 'It leaves the Hub on all your devices and can’t connect until it is paired again. Songs, playlists and plays stay in your library' +
      (only ? ', but ' + (only === 1 ? 'one song is' : only.toLocaleString() + ' songs are') + ' only on it and won’t play from here' : '') +
      '. Nothing is deleted on it.',
    confirm: 'Forget', danger: true,
  });
  if (!ok) return null;
  const r = await post('/api/household/remove', id ? {id, uid} : {uid});
  if (!r._ok) return null;
  notify('Forgot ' + name);
  return r;
}

async function forgetHere(d) {
  const r = await forgetDevice(d);
  if (r) { info = r; draw(); }
}

function forgetComputer(c) {
  const d = (info.devices || []).find(x => x.uid === c.uid);
  return forgetHere({id: d && d.id, uid: c.uid, name: c.name});
}

// ── What this computer keeps: each of its drives (`/js/drives.js`) ──

// What a server is asked when it becomes one.
const CHOICES = [
  ['independent', 'Independent', 'Holds the songs you add or download here. The rest streams.'],
  ['mirror', 'Mirror', 'Holds every song of the library.'],
];

function choiceSeg(now, onPick, label) {
  return el('div', {class: 'seg', role: 'group', 'aria-label': label || 'Songs on this computer'},
    ...CHOICES.map(([k, name]) => el('button', {class: now === k ? 'on' : '', 'aria-pressed': String(now === k), onclick: () => onPick(k)}, name)));
}

let mineKey = null, phoneKey = null;

function ensureLayoutSlots() {
  const box = $('layBody');
  if (!box) return null;
  let mine = $('layMine'), ph = $('layPhone');
  if (!mine || !ph) {
    mine = el('div', {id: 'layMine'});
    ph = el('div', {id: 'layPhone'});
    box.replaceChildren(mine, ph);
  }
  return {mine, ph};
}

function renderLayout(s, now) {
  const slots = ensureLayoutSlots();
  if (!slots) return;
  const deviceTitle = (info && info.me && info.me.name) || s.name || 'This device';
  const again = (which = 'all') => {
    if (!app.S) return;
    if (which === 'mine') mineKey = null;
    else if (which === 'phone') phoneKey = null;
    else { mineKey = null; phoneKey = null; }
    renderLayout(app.S, true);
  };
  const nextMine = drivesSig(s) + acrossSig() + shared('smaller_format') + '|' + deviceTitle;
  if (now === true || nextMine !== mineKey) {
    mineKey = nextMine;
    const mine = driveRows(s, () => again('mine'));
    slots.mine.replaceChildren(section(deviceTitle, 'Every device sees every song. This is where the files on ' + deviceTitle + ' are, and what each of its drives holds.', ...mine));
  }
  const canPhone = rpcCan(s, 'keep.drive');
  pollPhoneDrive(s, () => again('phone'));
  const pName = phoneDriveName() || (app.live && app.live.name) || 'Phone';
  const nextPhone = canPhone + '|' + phoneDriveSig() + '|' + pName + '|' + acrossSig() + '|' + shared('smaller_format');
  if (now === true || nextPhone !== phoneKey) {
    phoneKey = nextPhone;
    const pNode = canPhone ? phoneDrive(s, () => again('phone')) : null;
    if (pNode) slots.ph.replaceChildren(section(pName, null, pNode));
    else slots.ph.replaceChildren();
  }
}

// ── Companion or the server (5.0 D2.1) ──

const ROLES = [
  ['companion', 'A Companion', 'Plays, downloads and streams, like a bigger phone.'],
  ['server', 'The server', 'Stays on for your other devices: keeps the music and streams it. Nothing plays here.'],
];

// Turning on server mode asks what it keeps (5.3 H2): Mirror first, since
// a server usually holds everything, but the user picks.
async function setRole(k, now) {
  if (k === 'server') {
    const pick = await serverPrompt(now);
    if (!pick) return;
    const c = await post('/api/layout', {choice: pick});
    if (!c._ok) return;
  }
  const r = await post('/api/role', {role: k});
  if (r._ok) { mineKey = null; notify(k === 'server' ? 'This computer is the server: nothing plays here' : 'This computer is a Companion: songs can play here'); }
}

function serverPrompt(now) {
  return new Promise(done => {
    let pick = now === 'independent' ? now : 'mirror';
    const holder = el('div', {style: 'padding:12px 0'});
    const text = el('div', {class: 'tiny mute'});
    const draw = () => {
      holder.replaceChildren(choiceSeg(pick, k => { pick = k; draw(); }, 'Songs on the server'));
      text.textContent = (CHOICES.find(c => c[0] === pick) || CHOICES[0])[2] + (pick === 'mirror' ? ' Suggested for a server, so every song can stream from it.' : '');
    };
    draw();
    let answered = false;
    const finish = v => { if (answered) return; answered = true; sh.close(); done(v); };
    const sh = openSheet({
      title: 'Make this computer the server?',
      subtitle: 'Which songs should be on it?',
      width: '560px',
      body: [
        el('div', {class: 'small'}, "Mai An will start with this computer, keep running without its page, come back after a crash and keep the computer awake on mains power. It streams, downloads and converts songs for your other devices. Nothing plays here."),
        holder,
        text,
      ],
      actions: [
        btn('Cancel', () => finish(null), 'ghost'),
        btn('Make it the server', () => finish(pick), 'primary'),
      ],
      onClose: () => finish(null),
    });
  });
}
''';
