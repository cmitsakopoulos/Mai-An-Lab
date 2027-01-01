/// Household drives, pairing, and shared device-control builders (`/js/household.js`).
/// Rendered directly on the Hub: the active device card in `#nodeInspector`
/// uses [roleControl], [iconControl], and [phoneSettingsNodes], while
/// [renderHousehold] maintains Drives (`#layBody`), Add a device (`#pairCard`,
/// `#hhAdd`), and unlinked household devices (`#hhOthers`) below the graph.
const uiHouseholdJs = r'''
import {$, el, fill, icon, btn, post, get, notify, agoMs, size, fieldError, qrPair, PAIR_BY_PIN} from '/js/core.js';
import {app} from '/js/state.js';
import {confirmPrompt, section, fold, row, renderManifestForm} from '/js/components.js';
import {shared, deviceIcon, pickIcon, acrossSig} from '/js/across.js';
import {rpcCan} from '/js/rpc.js';
import {driveRows, drivesSig, pollPhoneDrive, phoneDrive, phoneDriveSig, phoneDriveName, songsOf} from '/js/drives.js';

let rev = null, info = null, loading = false, adding = false, othersSig = null, pairSig = '';
const listeners = [];

const opt = (title, text, ...right) => row(null, title, text, ...right);

/// Latest `/api/household` payload (addresses, holds, devices, computers).
export const householdInfo = () => info;

/// Subscribe to `/api/household` refreshes so the Hub inspector stays fresh.
export function onHousehold(fn) { listeners.push(fn); }
function notifyListeners() { for (const fn of listeners) fn(); }

/// Called with every state on the Hub: renders Drives, Pairing, unlinked
/// devices, and reloads `/api/household` when the household revision changes.
export function renderHousehold(s) {
  renderLayout(s);
  renderPairCard(s);
  renderAddAndOthers(s);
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
export const holdsOf = uid => {
  const h = ((info || {}).holds || {})[uid];
  return h && h.songs ? songsOf(h.songs) + ', ' + size(h.bytes) : '';
};

/// Another icon for the device [uid], where the household has it.
export const iconControl = uid => deviceIcon(uid)
  ? opt('Icon', 'Shown on all your devices.', btn('Change…', e => pickIcon(e.currentTarget, uid), 'ghost'))
  : null;

function streamSummary(fields) {
  const mode = fields.find(f => f.key === 'companion.stream_songs');
  if (!mode) return '';
  const choice = (mode.options || []).find(o => String(o.value) === String(mode.value));
  return (choice && choice.label) || String(mode.value || '');
}

/// Expandable Streaming fold, and Stay reachable, for a Phone node.
export function phoneSettingsNodes(uid, ctrls) {
  if (!ctrls) return [];
  const out = [];
  if (ctrls.streaming.length) {
    out.push(fold('dev-' + uid + '-streaming', {title: 'Streaming', sub: streamSummary(ctrls.streaming)},
      el('div', {class: 'mf-inline'}, renderManifestForm([{title: null, fields: ctrls.streaming}], {
        busyKeys: ctrls.busyKeys, rowIds: true, onAction: ctrls.onAction, onChange: ctrls.onChange,
      }))));
  }
  // Turned on from the phone; its limits matter only while it is on.
  const reach = ctrls.reachable.find(f => f.key === 'companion.stay_reachable');
  if (reach) {
    const line = opt('Stay reachable', reach.value ? 'On: this computer can reach it with Mai An closed.' : 'Off. Turn it on from the phone: its Quick Settings tile, or its Hub.');
    line.id = 'set-companion.stay_reachable';
    const limits = ctrls.reachable.filter(f => f !== reach);
    out.push(line, reach.value && limits.length ? el('div', {class: 'dev-subcard'},
      renderManifestForm([{title: null, fields: limits}], {
        busyKeys: ctrls.busyKeys, rowIds: true, onAction: ctrls.onAction, onChange: ctrls.onChange,
      })) : null);
  }
  return out;
}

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
  let formRow;
  const goBtn = btn('Pair', async () => {
    if (adding) return;
    const missing = [address, pin].filter(i => !i.value.trim());
    if (missing.length) { fieldError(missing, 'Type its address and PIN', formRow); return; }
    adding = true; goBtn.disabled = true; goBtn.lastChild.textContent = 'Pairing…';
    try {
      const r = await post('/api/household/add', {address: address.value, pin: pin.value});
      if (r._ok) { info = r; address.value = pin.value = ''; notify('Paired: the library syncs now'); }
    } finally { adding = false; goBtn.disabled = false; goBtn.lastChild.textContent = 'Pair'; draw(); }
  }, '', 'plus');
  pin.addEventListener('keydown', e => { if (e.key === 'Enter') goBtn.click(); });
  formRow = el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, address, pin, goBtn);
  return [el('div', {class: 'small mute', style: 'padding-bottom:10px'}, 'Its address and PIN are on that computer, in Hub → Add a device.'), formRow,
    el('div', {class: 'tiny mute', style: 'padding-top:10px'}, 'Is it somewhere else? Pair it with your phone there, and it connects here by itself.')];
}

function renderPairCard(s) {
  if (!$('pairCard')) return;
  const pSig = JSON.stringify([!!s.services.phone, s.pin, s.ips, s.port, s.name, s.remote && s.remote.id, s.remote && s.remote.relay]);
  if (pSig === pairSig) return;
  pairSig = pSig;
  const addr = s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network';
  fill('pairCard',
    !s.services.phone ? el('div', {class: 'notice warn', style: 'margin-bottom:10px'}, 'Phone connection is off, so nothing can pair. Turn it on in Settings → This computer.') : null,
    el('div', {class: 'small mute'}, 'On the phone: ' + PAIR_BY_PIN + ', then this PIN:'),
    el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
    el('div', {class: 'small mute', style: 'margin:8px 0 12px'}, 'By hand: ', el('span', {class: 'mono'}, addr)),
    el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), '', 'undo')),
    qrPair(s));
}

function renderAddAndOthers(s) {
  if ($('hhAdd') && !$('hhAdd').childElementCount) fill('hhAdd', ...addForm());
  if (!info) return;
  const me = info.me || {}, others = info.others || [];
  if ($('pinPaused')) {
    fill('pinPaused', me.pin_paused || null);
    $('pinPaused').hidden = !me.pin_paused;
  }
  if (!$('hhOthers')) return;
  const sig = JSON.stringify(others.map(o => [o.uid, o.name, o.kind, o.joining, o.can]));
  if (sig === othersSig) return;
  othersSig = sig;
  if (!others.length) { fill('hhOthers'); return; }
  fill('hhOthers',
    fold('others', {ic: 'people', title: 'Not linked yet', sub: 'Your devices that haven’t met this computer', right: String(others.length)},
      ...others.map(otherRow)));
}

/// The devices' steps are read with the library's health (health.js).
export function stepsChanged() { notifyListeners(); }

function draw() {
  othersSig = null;
  if (app.S) {
    renderAddAndOthers(app.S);
    renderLayout(app.S);
  }
  notifyListeners();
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

// ── What this computer keeps: each of its drives (`/js/drives.js`) ──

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
    slots.mine.replaceChildren(section('Drives', 'Every device sees every song. This is where the files on ' + deviceTitle + ' are, and what each of its drives holds.', ...mine));
  }
  const canPhone = rpcCan(s, 'keep.drive');
  pollPhoneDrive(s, () => again('phone'));
  const pName = phoneDriveName() || (app.live && app.live.name) || 'Phone';
  const nextPhone = canPhone + '|' + phoneDriveSig() + '|' + pName + '|' + acrossSig() + '|' + shared('smaller_format');
  if (now === true || nextPhone !== phoneKey) {
    phoneKey = nextPhone;
    const pNode = canPhone ? phoneDrive(s, () => again('phone')) : null;
    if (pNode) slots.ph.replaceChildren(section('Music on it', null, pNode));
    else slots.ph.replaceChildren();
  }
}

// ── Companion or the server (unified for this computer and other computers) ──

const ROLES = [
  ['companion', 'A Companion', 'Plays, downloads and streams, like a bigger phone.'],
  ['server', 'The server', 'Stays on for your other devices: keeps the music and streams it. Nothing plays here.'],
];

/// Unified role switcher: [uid] null = this computer, otherwise another computer.
/// Never asks whole-computer single-drive layout questions: each drive keeps its
/// own role in Drives below.
export async function setComputerRole(uid, name, nextRole, currentRole) {
  if (nextRole === currentRole) return false;
  if (nextRole === 'server') {
    const ok = await confirmPrompt({
      title: 'Make ' + name + ' the server?',
      message: uid == null
        ? 'Mai An will start with this computer, keep running without its page, come back after a crash, and keep the computer awake on mains power. It streams, downloads and converts songs for your other devices. Nothing plays here.'
        : 'It stays on and streams to your other devices. Nothing will play on it.',
      confirm: 'Make it the server',
    });
    if (!ok) return false;
  }
  const r = uid == null
    ? await post('/api/role', {role: nextRole})
    : await post('/api/household/role', {uid, role: nextRole});
  if (r._ok) {
    mineKey = null;
    notify(name + (nextRole === 'server' ? ' is the server now: nothing plays here' : ' is a Companion now: songs can play here'));
    return true;
  }
  return false;
}

/// Inline segmented role control row for the active computer card on Hub.
export function roleControl(s, {uid = null, name, role, locked = false}) {
  const cur = role === 'server' ? 'server' : 'companion';
  const seg = locked ? null : el('div', {class: 'seg', role: 'group', 'aria-label': uid == null ? 'This computer is' : name + ' is'},
    ...ROLES.map(([k, label]) => el('button', {
      type: 'button',
      class: cur === k ? 'on' : '',
      'aria-pressed': String(cur === k),
      onclick: () => setComputerRole(uid, name, k, cur),
    }, label)));
  const text = (ROLES.find(r => r[0] === cur) || ROLES[0])[2]
    + (locked ? ' It has no desktop, so it is always the server.' : '');
  return opt(uid == null ? 'This computer is' : 'Role', text, seg);
}
''';
