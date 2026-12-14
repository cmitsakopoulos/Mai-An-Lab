/// Settings → Household (`/js/household.js`, 5.0 C.2–C.5): the other
/// computers this one shares its library with, pairing with one more by
/// its address and PIN, and every device paired here, each removable.
const uiHouseholdJs = r'''
import {$, el, fill, badge, btn, post, get, notify, agoMs, size, fieldError} from '/js/core.js';
import {confirmPrompt, openSheet} from '/js/components.js';

let rev = null, info = null, loading = false, adding = false, open = false;

/// Called with every state: fetches again when the household changed or
/// a round started or ended.
export function renderHousehold(s) {
  renderLayout(s);
  const h = s.household || {rev: 0, busy: false};
  const key = h.rev + ':' + h.busy;
  if (key !== rev && !loading) load(key);
}

async function load(key) {
  loading = true;
  try { info = await get('/api/household'); rev = key; } catch (_) { /* next state tries again */ } finally { loading = false; draw(); }
}

const kinds = {phone: 'Phone', computer: 'Computer'};
const seen = iso => { const t = Date.parse(iso); return isNaN(t) ? '' : 'last seen ' + agoMs(t); };

function computerRow(c) {
  const status = c.running ? 'Syncing…'
    : c.error ? c.error
    : c.synced ? 'Synced ' + agoMs(c.synced) + (c.in || c.out ? ' · ' + (c.in || 0) + ' in, ' + (c.out || 0) + ' out' : '')
    : 'Not synced yet';
  return el('div', {class: 'row', style: 'gap:8px;padding:8px 0'},
    el('div', {class: 'grow'},
      el('div', {}, c.name, ' ', c.error ? badge('Trouble', 'warn') : null),
      el('div', {class: 'tiny mute'}, c.address + ' · ' + status)),
    btn('Remove', () => removeComputer(c), 'ghost small'));
}

function deviceRow(d) {
  return el('div', {class: 'row', style: 'gap:8px;padding:6px 0'},
    el('div', {class: 'grow'},
      el('div', {}, d.name || 'Device'),
      el('div', {class: 'tiny mute'}, (kinds[d.kind] || 'Device') + ' · ' + seen(d.seen))),
    btn('Remove', () => removeDevice(d), 'ghost small'));
}

function addForm() {
  const address = el('input', {type: 'text', placeholder: 'Address, like 192.168.1.20', 'aria-label': 'Address of the other computer', autocomplete: 'off', style: 'flex:1;min-width:180px'});
  const pin = el('input', {type: 'text', placeholder: 'PIN', 'aria-label': 'Its PIN', inputmode: 'numeric', autocomplete: 'off', maxlength: '12', style: 'width:90px'});
  let row;
  const go = btn(adding ? 'Pairing…' : 'Pair', async () => {
    if (adding) return;
    const missing = [address, pin].filter(i => !i.value.trim());
    if (missing.length) { fieldError(missing, 'Type its address and PIN', row); return; }
    adding = true; go.disabled = true; go.lastChild.textContent = 'Pairing…';
    try {
      const r = await post('/api/household/add', {address: address.value, pin: pin.value});
      if (r._ok) { info = r; open = false; notify('Paired: the library syncs now'); }
    } finally { adding = false; draw(); }
  }, '', 'plus');
  pin.addEventListener('keydown', e => { if (e.key === 'Enter') go.click(); });
  row = el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, address, pin, go,
    btn('Cancel', () => { open = false; draw(); }, 'ghost'));
  return el('div', {style: 'padding:10px 0'},
    el('div', {class: 'small mute', style: 'padding-bottom:8px'}, 'On the other computer, open Settings → Household to see its address and PIN.'),
    row);
}

function draw() {
  if (!info) return;
  const cs = info.computers || [], ds = (info.devices || []).filter(d => d.kind !== 'computer');
  const trouble = cs.some(c => c.error);
  fill('hhRight', cs.length ? badge(cs.length === 1 ? '1 computer' : cs.length + ' computers', trouble ? 'warn' : 'ok') : null);
  const me = info.me || {};
  fill('hhBody',
    el('div', {class: 'small', style: 'font-weight:600;padding-top:4px'}, 'Other computers'),
    cs.length ? cs.map(computerRow) : el('div', {class: 'small mute', style: 'padding:6px 0'}, 'None yet. A computer added here keeps the same library as this one, both ways.'),
    open ? addForm() : el('div', {class: 'row', style: 'gap:8px;padding:8px 0'},
      btn('Add a computer', () => { open = true; draw(); }, cs.length ? 'ghost' : '', 'plus'),
      cs.length ? btn('Sync now', syncNow, 'ghost', 'refresh') : null),
    el('div', {class: 'tiny mute', style: 'padding-bottom:10px'},
      'This one: ' + (me.addresses && me.addresses.length ? me.addresses.join(' or ') : 'no network address') + ' · PIN ', el('span', {class: 'mono'}, me.pin || '')),
    el('div', {class: 'small', style: 'font-weight:600;padding-top:6px;border-top:1px solid var(--line)'}, ds.length ? 'Paired devices' : 'No device is paired'),
    ...ds.map(deviceRow));
}

async function syncNow() {
  const r = await post('/api/household/sync');
  if (r._ok) { info = r; draw(); notify('Synced'); }
}

async function removeComputer(c) {
  const ok = await confirmPrompt({title: 'Remove ' + c.name + '?', message: 'The two stop sharing the library. What each has stays. Adding it again needs its PIN.', confirm: 'Remove', danger: true});
  if (!ok) return;
  const d = (info.devices || []).find(x => x.uid === c.uid);
  const r = d ? await post('/api/household/remove', {id: d.id}) : await post('/api/household/remove', {uid: c.uid});
  if (r._ok) { info = r; draw(); notify(c.name + ' is removed'); }
}

async function removeDevice(d) {
  const ok = await confirmPrompt({title: 'Remove ' + (d.name || 'this device') + '?', message: 'Its key stops working here. It needs the PIN to pair again. Other devices stay paired.', confirm: 'Remove', danger: true});
  if (!ok) return;
  const r = await post('/api/household/remove', {id: d.id});
  if (r._ok) { info = r; draw(); notify((d.name || 'The device') + ' is removed'); }
}

// ── What this computer keeps (5.0 D.3) ──

const MODES = [
  ['own', 'What I put here', 'Nothing comes on its own. Songs on other devices show grey; get them when you want them.'],
  ['picked', 'What I mark', 'Songs you mark “Keep on this computer” come here on their own, from whichever device has them.'],
  ['all', 'Everything', 'Every song in the library comes here, from the other computers and from the phone while it is connected. Right for a server.'],
];
const KEEP_FORMATS = [
  {wire: 'original', label: 'Original', subtitle: 'Keep the original file'},
  {wire: 'flac_16', label: 'CD', subtitle: '16-bit FLAC'},
  {wire: 'aac_320k', label: 'High', subtitle: 'MP3 / AAC 320 kbps'},
  {wire: 'aac_256k', label: 'AAC 256', subtitle: 'AAC 256 kbps'},
  {wire: 'aac_192k', label: 'AAC 192', subtitle: 'AAC 192 kbps'},
];
let layoutKey = null;

export const cacheSize = bytes => bytes < 1024 ? bytes + ' B' : size(bytes);

export function clearCacheButton(used) {
  const button = btn('Clear', async () => {
    if (await confirmPrompt({title: 'Clear streamed songs on this computer?', message: 'Temporary copies will be removed. Files in use stay available for playback.', confirm: 'Clear'})) {
      await post('/api/stream-cache/clear');
    }
  }, 'ghost');
  button.disabled = !used;
  return button;
}

function cacheSetting(cache) {
  const choices = [[500 * 2**20, '500 MB'], ...[1, 2, 5, 10].map(n => [n * 2**30, n + ' GB'])];
  if (!choices.some(([n]) => n === cache.limit)) choices.push([cache.limit, cacheSize(cache.limit)]);
  const picker = el('select', {'aria-label': 'Cache limit', onchange: async () => {
    const r = await post('/api/stream-cache/limit', {bytes: Number(picker.value)});
    if (!r._ok) picker.value = String(cache.limit);
  }}, ...choices.map(([n, label]) => el('option', {value: n, selected: n === cache.limit}, label)));
  return el('div', {class: 'opt'}, el('div', {}, el('div', {class: 't'}, 'Cache for streamed songs'),
    el('div', {class: 'x'}, cache.used == null ? 'Usage unavailable' : cacheSize(cache.used) + ' used on this computer')),
    el('div', {class: 'row'}, picker, clearCacheButton(cache.used)));
}

function renderLayout(s) {
  const L = s.layout;
  if (!L || !$('layBody')) return;
  const fmt = L.format || 'original';
  const formats = Array.isArray(L.formats) && L.formats.length ? L.formats : KEEP_FORMATS;
  const key = [s.stream_cache?.used, s.stream_cache?.limit, s.role, L.mode, fmt, L.kept, L.missing, (s.fetch || {}).left].join('|');
  if (key === layoutKey) return;
  layoutKey = key;
  const cur = MODES.find(m => m[0] === L.mode) || MODES[0];
  const curFmt = formats.find(f => f.wire === fmt) || formats[0];
  const seg = el('div', {class: 'seg', role: 'group', 'aria-label': 'What this computer keeps'},
    ...MODES.map(([k, label]) => el('button', {class: L.mode === k ? 'on' : '', 'aria-pressed': String(L.mode === k), onclick: () => setMode(k)}, label)));
  const fmtSeg = el('div', {class: 'seg', role: 'group', 'aria-label': 'Keep files here as'},
    ...formats.map(f => el('button', {class: fmt === f.wire ? 'on' : '', 'aria-pressed': String(fmt === f.wire), onclick: () => setKeepFormat(f.wire, f.label)}, f.label)));
  const left = (s.fetch || {}).left || 0;
  fill('layRight', L.mode === 'own' ? null : badge(L.missing ? L.missing + ' to come' : 'All here', L.missing ? '' : 'ok'));
  const server = s.role === 'server';
  // 5.2 D17: Linux is always the server; the switch is shown, not offered.
  const roleSeg = s.server_only ? badge('The server') : el('div', {class: 'seg', role: 'group', 'aria-label': 'This computer is'},
    ...ROLES.map(([k, label]) => el('button', {class: s.role === k ? 'on' : '', 'aria-pressed': String(s.role === k), onclick: () => setRole(k)}, label)));
  const roleText = (ROLES.find(r => r[0] === s.role) || ROLES[0])[2] + (s.server_only ? ' On Linux, Mai An is always the server.' : '');
  fill('layBody',
    el('div', {class: 'opt', style: 'border-top:0'},
      el('div', {}, el('div', {class: 't'}, 'This computer is'), el('div', {class: 'x'}, roleText)),
      roleSeg),
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'This computer keeps'), el('div', {class: 'x'}, cur[2])),
      seg),
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'Keep files here as'), el('div', {class: 'x'}, curFmt.subtitle + '. Synced to the household; downloads and copies sent here follow this rule.')),
      fmtSeg),
    s.stream_cache ? cacheSetting(s.stream_cache) : null,
    server && L.mode !== 'all' ? el('div', {class: 'tiny mute', style: 'padding:6px 0'}, 'A server usually keeps Everything, so the other devices can stream any song from it.') : null,
    L.mode === 'picked' ? el('div', {class: 'tiny mute', style: 'padding:6px 0'},
      (L.kept ? L.kept + ' song' + (L.kept === 1 ? '' : 's') + ' marked' : 'No song is marked yet') + '. Mark songs in the Library: their ⋯ menu, Keep on this computer.') : null,
    L.mode !== 'own' && L.missing ? el('div', {class: 'tiny mute', style: 'padding:6px 0'},
      left ? 'Getting them now.' : 'They come when a device that has them is reachable.') : null,
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'Free up space'), el('div', {class: 'x'}, L.mode === 'all'
        ? 'Not while this computer keeps everything: what went would come back.'
        : 'Removes music from this computer that another device holds the very same file of, the longest unplayed first. The songs stay in your library.')),
      L.mode === 'all' ? null : btn('Free up space…', freeUpSheet, '', 'trash')),
    el('div', {class: 'tiny mute', style: 'padding-top:6px'}, 'Each device chooses for itself. For the same music everywhere, choose Everything on each; for a server that holds it all, choose Everything there and What I mark on the others.'));
}

// ── Companion or the server (5.0 D2.1) ──

const ROLES = [
  ['companion', 'A Companion', 'A full player, like a bigger phone: songs play and download here, and it sends and streams songs.'],
  ['server', 'The server', 'Keeps music, sends it to the other devices and streams it. Nothing plays or downloads here.'],
];

async function setRole(k) {
  if (k === 'server') {
    const ok = await confirmPrompt({title: 'Make this computer the server?', message: "As the server, this Mac won't play or download. Downloads will run on your phone or another Companion. A download running here stops, and the Qobuz, Deezer and Soulseek logins kept here are deleted. Your phone and any Companion can still stream songs from it.", confirm: 'Make it the server'});
    if (!ok) return;
  }
  const r = await post('/api/role', {role: k});
  if (r._ok) { layoutKey = null; notify(k === 'server' ? 'This computer is the server: nothing plays here' : 'This computer is a Companion: songs can play here'); }
}

async function setMode(k) {
  const r = await post('/api/layout', {mode: k});
  if (r._ok) { layoutKey = null; notify(k === 'own' ? 'Only what you put here stays here' : k === 'picked' ? 'Marked songs come here on their own' : 'Every song comes here'); }
}

async function setKeepFormat(wire, label) {
  const r = await post('/api/layout/format', {format: wire});
  if (r._ok) { layoutKey = null; notify('Files kept here as ' + (label || wire)); }
}

// ── Free up space (5.0 D.5) ──

const AMOUNTS = [1e9, 5e9, 10e9, 25e9, 50e9, 100e9];

async function freeUpSheet() {
  const c = await post('/api/library/free_up', {check: true});
  if (!c._ok) return;
  if (!c.couldFiles) {
    notify('Nothing can go: no other device holds music this computer has', {kind: 'problem'});
    return;
  }
  const choices = AMOUNTS.filter(a => a < c.could);
  let pick = choices.length ? choices[Math.min(1, choices.length - 1)] : c.could;
  const seg = el('div', {class: 'seg', role: 'group', 'aria-label': 'How much to free'});
  const draw = () => seg.replaceChildren(
    ...choices.map(a => el('button', {class: pick === a ? 'on' : '', 'aria-pressed': String(pick === a), onclick: () => { pick = a; draw(); }}, size(a))),
    el('button', {class: pick === c.could ? 'on' : '', 'aria-pressed': String(pick === c.could), onclick: () => { pick = c.could; draw(); }}, 'All that can go'));
  draw();
  const sh = openSheet({
    title: 'Free up space',
    subtitle: 'Music on this computer: ' + size(c.here) + ' in ' + c.files + ' files',
    width: '520px',
    body: [
      el('div', {class: 'small'}, 'Up to ' + size(c.could) + ' (' + c.couldFiles + ' files) is of songs another device also has. Each file goes only if another device holds the very same one; the rest stay.'),
      el('div', {style: 'padding:12px 0'}, seg),
      el('div', {class: 'tiny mute'}, 'The longest unplayed go first. Songs you marked “Keep on this computer” stay. The songs stay in your library, grey here, and can come back from a device that has them.'),
    ],
    actions: [
      btn('Cancel', () => sh.close(), 'ghost'),
      btn('Free up space', async () => {
        sh.setActions([btn('Freeing…', null, 'ghost')]);
        const r = await post('/api/library/free_up', {bytes: pick});
        sh.close();
        if (!r._ok) return;
        const why = r.failed.length ? ' — ' + r.failed[0] : r.kept ? ' — ' + r.kept + ' kept: no other device is known to hold the same file' : '';
        notify('Freed ' + size(r.bytes) + ' (' + r.files + (r.files === 1 ? ' file' : ' files') + ')' + why, {kind: r.failed.length ? 'problem' : 'confirm'});
      }, 'danger', 'trash'),
    ],
  });
}
''';
