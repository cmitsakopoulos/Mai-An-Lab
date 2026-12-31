/// Settings → Devices, and Music on this computer (`/js/household.js`, 5.0
/// C.2–C.5): laid out as the phone's Devices & Sync page (5.3). Every device
/// is a row that opens to what can be done with it; adding one, by PIN, QR
/// code or address, is the last row. Below: what this computer keeps.
const uiHouseholdJs = r'''
import {$, el, fill, icon, btn, post, get, notify, agoMs, size, fieldError, viaOf, remote} from '/js/core.js';
import {app} from '/js/state.js';
import {confirmPrompt, openSheet, choosePath} from '/js/components.js';
import {stepOf} from '/js/health.js';

let rev = null, info = null, loading = false, adding = false, devSig = null;

// ── Rows that open in place, as on the phone ──

const opened = new Set();

/// A row with an icon that opens to [body]. [id] keeps it open while the
/// page redraws, and is where `#settings/<id>` lands.
function fold(id, {ic, lead, title, sub, right}, ...body) {
  const d = el('details', {class: 'fr', id: 'set-' + id, open: opened.has(id)},
    el('summary', {}, lead || el('div', {class: 'thumb acc'}, icon(ic)),
      el('div', {class: 't'}, el('b', {}, title), sub ? el('small', {}, sub) : null),
      right ? el('div', {class: 'end small mute'}, right) : null),
    el('div', {class: 'fr-body'}, ...body));
  d.addEventListener('toggle', () => { if (d.isConnected) d.open ? opened.add(id) : opened.delete(id); });
  return d;
}

const opt = (title, text, ...right) => el('div', {class: 'opt'},
  el('div', {}, el('div', {class: 't'}, title), text ? el('div', {class: 'x'}, text) : null),
  right.length ? el('div', {class: 'btns'}, ...right) : null);

/// A device's icon and how it is reached: green when connected; a cross when
/// not, red only for the server, since the others come and go.
const LINKS = {on: 'Connected', trouble: 'Connected, with a problem', lost: 'Not connected', away: 'Not connected'};
const devIcon = (ic, link) => el('div', {class: 'dv ' + link, role: 'img', 'aria-label': LINKS[link]}, icon(ic),
  link === 'on' ? null : el('span', {class: 'dv-m'}, link === 'trouble' ? '!' : icon('x')));

/// Called with every state: fetches again when the household changed or
/// a round started or ended.
export function renderHousehold(s) {
  renderLayout(s);
  drawDevices(s);
  const h = s.household || {rev: 0, busy: false};
  const key = h.rev + ':' + h.busy;
  if (key !== rev && !loading) load(key);
}

async function load(key) {
  loading = true;
  try { info = await get('/api/household'); rev = key; } catch (_) { /* next state tries again */ } finally { loading = false; draw(); }
}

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
  return fold('me', {lead: devIcon(server ? 'server' : 'mac', 'on'), title: me.name || s.name, sub: 'This computer' + (server ? ' · the server' : '')},
    opt('This computer is', text, seg),
    opt('Address', me.addresses && me.addresses.length ? me.addresses.join(' or ') : 'No network address'));
}

function phoneRow(s, d) {
  const c = (s.clients || []).find(c => c.device_id === 'uid:' + d.uid) || (s.clients || []).find(c => c.name === d.name);
  const up = c && app.live && app.live.name === c.name;
  const away = !up && s.away && s.away.device === d.name ? s.away : null;
  return fold('dev-' + d.uid, {lead: devIcon('phone', up ? 'on' : 'away'), title: d.name || 'Phone',
    sub: [up ? 'Connected' : 'Not connected', stepOf(d.uid) || (up ? '' : seen(d.seen))].filter(Boolean).join(' · ')},
    away ? opt(away.title, away.detail) : null,
    up ? opt('Reached over', viaOf(c)) : null,
    c && c.app_version ? opt('Mai An', 'Version ' + c.app_version.replace('+', ' (') + (c.app_version.includes('+') ? ')' : '')) : null,
    forgetOpt(() => forgetHere({id: d.id, uid: d.uid, name: d.name || 'this device'})));
}

function computerRow(s, c) {
  const server = (roleOf(s, c.uid) || c.role) === 'server';
  const link = !c.error ? 'on' : c.refused ? 'trouble' : server ? 'lost' : 'away';
  const synced = c.synced ? 'Synced ' + agoMs(c.synced) : 'Not synced yet';
  return fold('dev-' + c.uid, {lead: devIcon(server ? 'server' : 'mac', link), title: c.name,
    sub: (server ? 'The server · ' : '') + (c.running ? 'Syncing…' : c.error ? (c.refused ? 'Needs pairing again' : 'Not connected') + (c.synced ? ' · synced ' + agoMs(c.synced) : '') : (c.away ? 'Away from home · ' : '') + synced)},
    c.error ? opt(c.refused ? 'It no longer knows this computer' : 'Could not reach it', c.error) : null,
    opt('Library', synced + (c.in || c.out ? ' · ' + (c.in || 0) + ' in, ' + (c.out || 0) + ' out' : ''), btn('Sync now', syncNow, 'ghost', 'refresh')),
    c.away ? opt('Encrypted link', 'It is on another network. Songs and changes go over the internet, readable only by your devices.') : opt('Address', c.address),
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
  return [el('div', {class: 'small mute', style: 'padding-bottom:10px'}, 'On the other computer, open Settings → Devices & Sync → Add a device for its address and PIN. Once is enough: your other devices then know it too.'), row,
    el('div', {class: 'tiny mute', style: 'padding-top:10px'}, 'Is it somewhere else? Pair it with your phone there. The phone introduces it to your server, and they connect over an encrypted link.')];
}

/// The devices' steps are read with the library's health (health.js).
export function stepsChanged() { if (app.S) drawDevices(app.S); }

function draw() {
  devSig = null;
  if (app.S) drawDevices(app.S);
}

/// Redrawn only when something it shows changed, and once a minute for the
/// times in it.
function drawDevices(s) {
  if (!info || !$('hhBody')) return;
  if (!$('hhAdd').childElementCount) fill('hhAdd', ...addForm());
  const me = info.me || {}, cs = info.computers || [], ds = (info.devices || []).filter(d => d.kind !== 'computer'), others = info.others || [];
  const live = app.live;
  const sig = JSON.stringify([info, ds.map(d => stepOf(d.uid)), s.role, s.server_only, live && [live.name, live.ip, live.app_version], s.remote && s.remote.path, s.away && s.away.at, (s.layout || {}).choice,
    ((s.household || {}).devices || []).map(d => d.uid + d.role), Math.floor(Date.now() / 60000)]);
  if (sig === devSig) return;
  devSig = sig;
  fill('pinPaused', me.pin_paused || null);
  $('pinPaused').hidden = !me.pin_paused;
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

// ── What this computer keeps (5.0 D.3) ──

// Two questions (5.3), as on the phone: what it keeps, and in which quality.
const CHOICES = [
  ['independent', 'Songs I choose', 'What you add here and the songs you download from your other devices. The rest streams.'],
  ['mirror', 'Every song', 'New songs come here by themselves from your other devices.'],
];

// Stream from first (5.3 R10) and stream quality (5.3): the same switch and
// dropdown as the phone's.
function streamPrefs(sp) {
  const options = [['server', 'The server'], ['best', 'Best copy'], ...(sp.devices || []).map(d => [d.uid, d.name || 'A computer'])];
  if (!options.some(o => o[0] === sp.first)) options.push([sp.first, 'A device not here now']);
  const first = el('select', {'aria-label': 'Stream from first', onchange: async () => {
    const r = await post('/api/stream-prefs', {first: first.value});
    if (!r._ok) first.value = sp.first;
  }}, ...options.map(([v, label]) => el('option', {value: v, selected: v === sp.first}, label)));
  const firstText = sp.first === 'best' ? 'Whichever device has the best file.'
    : sp.first === 'server' ? (sp.has_server ? 'The server, when it has the song.' : 'The server, when there is one; else the best copy.')
    : 'That computer, when it has the song.';
  const on = !!sp.originals_metered;
  const input = el('input', {type: 'checkbox', checked: on, 'aria-label': 'Full quality on metered networks'});
  input.addEventListener('change', async () => {
    const r = await post('/api/stream-prefs', {originals_metered: input.checked});
    if (!r._ok) input.checked = on;
  });
  return [
    opt('Stream from first', firstText, first),
    el('label', {class: 'opt', style: 'cursor:pointer'}, el('div', {}, el('div', {class: 't'}, 'Full quality on metered networks'),
      el('div', {class: 'x'}, 'On a hotspot or in Low Data Mode. Off, songs are made smaller there, so they start sooner and stop less.')),
      el('span', {class: 'switch'}, input, el('span', {}))),
  ];
}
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
  return el('div', {class: 'opt'}, el('div', {}, el('div', {class: 't'}, 'Keep streamed songs, at most'),
    el('div', {class: 'x'}, cache.used == null ? 'Usage unavailable' : cacheSize(cache.used) + ' used. What played longest ago goes first.')),
    el('div', {class: 'row'}, picker, clearCacheButton(cache.used)));
}

function choiceSeg(now, onPick, label) {
  return el('div', {class: 'seg', role: 'group', 'aria-label': label || 'What this computer keeps'},
    ...CHOICES.map(([k, name]) => el('button', {class: now === k ? 'on' : '', 'aria-pressed': String(now === k), onclick: () => onPick(k)}, name)));
}

/// Songs sent by hand between this computer and the phone: the format they go
/// out in, and the folder they come into.
const SENT_AS = [['original', 'Original'], ['aac_256k', 'AAC 256'], ['aac_vbr_max', 'AAC best']];
function sentByHand(s) {
  const now = (SENT_AS.find(q => q[0] === s.quality) || SENT_AS[2])[1];
  const pick = el('select', {'aria-label': 'Format sent to the phone', onchange: () => post('/api/quality', {quality: pick.value})},
    ...SENT_AS.map(([k, name]) => el('option', {value: k, selected: k === s.quality}, name)));
  return fold('sending', {ic: 'arrow', title: 'Songs you send yourself', sub: 'To the phone as ' + now},
    opt('Format sent to the phone', '', pick),
    opt('Folder for songs from the phone', s.receive_dir,
      s.headless || remote ? null : btn('Open', () => post('/api/open-folder'), 'ghost'),
      btn('Change…', async () => {
        const path = await choosePath({title: 'Save songs from the phone in', start: s.receive_dir, memo: 'receive'});
        if (path) await post('/api/choose-receive-dir', {path});
      }, 'ghost')));
}

function renderLayout(s) {
  const L = s.layout;
  if (!L || !$('layBody')) return;
  const choice = L.choice, look = L.look || {}, formats = L.formats || [];
  const sp = s.stream_prefs;
  const key = [s.quality, s.receive_dir, s.stream_cache?.used, s.stream_cache?.limit, JSON.stringify(sp || null), s.role, choice, L.format, L.kept, L.missing, L.above, JSON.stringify(look), JSON.stringify(s.quick || null), s.waiting_songs, s.drive_away, s.mac?.free, (s.fetch || {}).left, (s.fetch || {}).waiting].join('|');
  if (key === layoutKey) return;
  layoutKey = key;
  const cur = CHOICES.find(c => c[0] === choice) || CHOICES[1];
  const curFmt = formats.find(f => f.wire === L.format) || formats[0] || {};
  const left = (s.fetch || {}).left || 0;
  const mirrors = choice !== 'independent';
  const server = s.role === 'server';
  const kept = L.kept ? songsOf(L.kept) + ' chosen' : 'No song is chosen yet';
  fill('layRight');
  fill('layBody',
    ...keepBar(L, s, left),
    driveAway(s),
    fold('keeps', {ic: 'check', title: 'What it keeps', sub: cur[1] + ', ' + (curFmt.label || 'Original')},
      el('div', {class: 'rads', role: 'radiogroup', 'aria-label': 'What this computer keeps'},
        ...(server ? [...CHOICES].reverse() : CHOICES).map(([k, name, text]) => el('button', {class: 'rad' + (choice === k ? ' on' : ''), role: 'radio', 'aria-checked': String(choice === k), onclick: () => setChoice(k, choice, server)},
          el('span', {class: 'rad-o'}), el('span', {}, el('b', {}, name), el('small', {}, text + (server && k === 'mirror' ? ' Suggested for a server.' : '')))))),
      mirrors ? null : el('div', {class: 'tiny mute', style: 'padding:2px 0 10px'}, kept + '. Choose more in the Library: a song’s ⋯ menu, Download to this computer.'),
      opt('Quality', qualityText(L, curFmt, server), qualityPick(L, formats, server))),
    ...quickCopies(s),
    server ? null : fold('streaming', {ic: 'wave', title: 'Streaming', sub: 'Songs whose files are on another device'},
      ...(sp ? streamPrefs(sp) : []), s.stream_cache ? cacheSetting(s.stream_cache) : null),
    server && s.stream_cache ? fold('streaming', {ic: 'wave', title: 'Streamed songs', sub: s.stream_cache.used == null ? 'Kept for a while' : cacheSize(s.stream_cache.used) + ' kept for a while'}, cacheSetting(s.stream_cache)) : null,
    sentByHand(s),
    mirrors ? null : el('div', {class: 'fr-row'}, el('div', {class: 'thumb acc'}, icon('trash')),
      el('div', {class: 't'}, el('b', {}, 'Free up space'), el('small', {}, 'Removes files another device also holds, the longest unplayed first')),
      btn('Choose how much…', freeUpSheet, 'ghost')));
}

const songsOf = n => n.toLocaleString() + (n === 1 ? ' song' : ' songs');

function qualityText(L, f, server) {
  if (!f.wire || f.wire === 'original') return 'The same file, unchanged.';
  const above = L.above && !server ? ' ' + songsOf(L.above) + ' here ' + (L.above === 1 ? 'is' : 'are') + ' larger than this: Convert copies, in the Library, makes them smaller.' : '';
  return f.subtitle + ', for songs that come from now on. Made from lossless files only: an MP3 or AAC stays as it is.' + above;
}

// Each quality with the room the songs take in it.
function qualityPick(L, formats, server) {
  const sizes = (L.look || {}).sizes || {};
  const text = f => f.label + (sizes[f.wire] ? ' · ' + size(sizes[f.wire]) : '') + ((server ? f.wire === 'original' : f.suggested) ? ' · suggested' : '');
  const pick = el('select', {'aria-label': 'Quality', onchange: async () => {
    // Songs that come smaller are no copy to fall back on: said before.
    if (L.choice === 'mirror' && L.format === 'original' && !await confirmPrompt({
      title: 'Save new songs as ' + (formats.find(f => f.wire === pick.value) || {}).label + '?',
      message: 'From now on this computer gets smaller copies made from the lossless files. The files already here stay as they are.\n\nThe lossless file of a new song is then only on the device it came from: delete it there, and it is gone.',
      confirm: 'Save smaller copies', cancel: 'Keep Original'})) { pick.value = L.format; return; }
    const r = await post('/api/layout', {format: pick.value});
    if (!r._ok) { pick.value = L.format; return; }
    layoutKey = null;
    notify('Songs that come here now: ' + r.format_label);
  }}, ...formats.map(f => el('option', {value: f.wire, selected: f.wire === L.format}, text(f))));
  return pick;
}

// How much of what it keeps is here, and the room it takes.
function keepBar(L, s, left) {
  const k = L.look || {}, free = s.mac && s.mac.free;
  if (k.counting) return [el('div', {class: 'small mute', role: 'status', style: 'padding-bottom:12px'}, 'Counting the music here…')];
  if (!k.songs) return [el('div', {class: 'small mute', style: 'padding-bottom:12px'}, 'No music here yet. Every song of your other devices still shows in the library, and streams.')];
  const coming = k.coming || 0, here = k.songs - coming, all = !coming;
  const line = (cls, label, n) => el('div', {class: 'lg'}, el('i', {class: cls}), el('span', {class: 'grow'}, label), el('span', {class: 'mute num'}, n));
  return [
    el('div', {class: 'keep-top'}, el('b', {}, size(k.bytes || 0)), el('span', {}, all ? (L.choice === 'mirror' ? 'All ' : '') + songsOf(k.songs) : here.toLocaleString() + ' of ' + songsOf(k.songs))),
    el('div', {class: 'bar big'}, el('i', {style: 'width:' + 100 * here / k.songs + '%'})),
    line('here', 'Here', here.toLocaleString()),
    all ? null : line('come', 'Still to come' + (s.fetch && s.fetch.waiting && left ? ' · waits: ' + s.fetch.waiting : left ? ' · coming now' : ' · when a device that has them connects'), coming.toLocaleString()),
    free != null ? line('free', 'Free on this computer', size(free)) : null,
  ];
}

// Music on an external drive: a small copy of each song stays on this
// computer's own disk, and plays while the drive is asleep or unplugged.
function driveAway(s) {
  const q = s.quick || {}, waiting = s.waiting_songs || 0;
  return s.drive_away ? el('div', {class: 'small', role: 'status', style: 'padding:8px 0;color:var(--warn)'},
    "The drive with the music isn't connected. " + (q.done ? 'Songs play from their quick copies' : 'Its songs come back with it') +
    (waiting ? ', and ' + songsOf(waiting) + ' that came meanwhile ' + (waiting === 1 ? 'waits' : 'wait') + ' here for it.' : '.')) : null;
}

function quickCopies(s) {
  const q = s.quick || {};
  if (!q.offered) return [];
  const input = el('input', {type: 'checkbox', checked: q.on, 'aria-label': 'Quick copies'});
  input.addEventListener('change', async () => {
    const on = input.checked;
    if (!on && q.done && !await confirmPrompt({title: 'Turn quick copies off?', message: size(q.bytes) + ' of copies on this computer go. The music on the drive stays as it is. While the drive is unplugged, its songs can\'t play.', confirm: 'Turn off'})) { input.checked = true; return; }
    const r = await post('/api/quick-copies', {on});
    if (!r._ok) input.checked = !on;
    layoutKey = null;
  });
  const how = !q.on ? null : q.songs && q.done >= q.songs ? 'All ' + songsOf(q.songs) + ' · ' + size(q.bytes)
    : (q.done || 0).toLocaleString() + ' of ' + songsOf(q.songs || 0) + ' · ' + size(q.bytes || 0) + (q.needs > q.bytes ? ' of about ' + size(q.needs) : '') + (q.waits && !s.drive_away ? ' · ' + q.waits : '');
  return [fold('quick', {ic: 'bolt', title: 'Quick copies', sub: how || 'Off'},
    el('label', {class: 'opt', style: 'cursor:pointer'},
      el('div', {}, el('div', {class: 't'}, 'Keep a small copy of each song here'),
        el('div', {class: 'x'}, "Your music is on another drive. An Opus copy on this computer's own disk starts at once, and plays while the drive sleeps or is unplugged. The files on the drive are never changed.")),
      el('span', {class: 'switch'}, input, el('span', {}))))];
}

// ── Companion or the server (5.0 D2.1) ──

const ROLES = [
  ['companion', 'A Companion', 'A full player, like a bigger phone: it plays, downloads and streams, on its own or with your other devices.'],
  ['server', 'The server', 'Optional: one computer that stays on for the others. It backs up the music and streams it to them. Nothing plays here.'],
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
  if (r._ok) { layoutKey = null; notify(k === 'server' ? 'This computer is the server: nothing plays here' : 'This computer is a Companion: songs can play here'); }
}

function serverPrompt(now) {
  return new Promise(done => {
    let pick = now === 'independent' ? now : 'mirror';
    const holder = el('div', {style: 'padding:12px 0'});
    const text = el('div', {class: 'tiny mute'});
    const draw = () => {
      holder.replaceChildren(choiceSeg(pick, k => { pick = k; draw(); }, 'What the server keeps'));
      text.textContent = (CHOICES.find(c => c[0] === pick) || CHOICES[0])[2] + (pick === 'mirror' ? ' Suggested for a server, so every song can stream from it.' : '');
    };
    draw();
    let answered = false;
    const finish = v => { if (answered) return; answered = true; sh.close(); done(v); };
    const sh = openSheet({
      title: 'Make this computer the server?',
      subtitle: 'What should it keep?',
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

async function setChoice(k, now, server) {
  if (k === now) return;
  if (k === 'independent' && server && !await confirmPrompt({
    title: 'Stop keeping every song on the server?',
    message: 'The files here stay. New songs no longer come by themselves, so a song that is only on your phone is lost with it.',
    confirm: 'Only songs I choose', cancel: 'Keep every song'})) return;
  const r = await post('/api/layout', {choice: k});
  if (!r._ok) return;
  layoutKey = null;
  notify(k === 'mirror' ? 'Every song comes here' : 'Songs you choose come here; the rest streams');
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
      el('div', {class: 'tiny mute'}, 'The longest unplayed go first. Songs you downloaded from another device or marked “Always keep” stay. The songs stay in your library, grey here, and can come back from a device that has them.'),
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
