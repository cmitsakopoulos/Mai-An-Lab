/// Settings → Household (`/js/household.js`, 5.0 C.2–C.5): the other
/// computers this one shares its library with, pairing with one more by
/// its address and PIN, and every device of the household. Each can be
/// forgotten, whether it is paired here, with another computer, or gone.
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
    btn('Forget', () => forgetComputer(c), 'ghost small'));
}

function deviceRow(d) {
  return el('div', {class: 'row', style: 'gap:8px;padding:6px 0'},
    el('div', {class: 'grow'},
      el('div', {}, d.name || 'Device'),
      el('div', {class: 'tiny mute'}, (kinds[d.kind] || 'Device') + ' · ' + seen(d.seen))),
    btn('Forget', () => forgetHere({id: d.id, uid: d.uid, name: d.name || 'this device'}), 'ghost small'));
}

/// How a device this computer has no link with gets one (5.3 H2).
const waitsOn = d => d.kind === 'phone' ? 'connects by itself when it is next on your network'
  : d.joining ? 'connects by itself when both are on'
  : (d.can || []).includes('joins') ? 'connects by itself soon'
  : 'has an older version: update it, or add it with its PIN';

/// A device paired with another computer, or gone quiet.
function otherRow(d) {
  return el('div', {class: 'row', style: 'gap:8px;padding:6px 0'},
    el('div', {class: 'grow'},
      el('div', {}, d.name || 'Device'),
      el('div', {class: 'tiny mute'}, (d.kind === 'phone' ? 'Phone' : 'Computer') + ' · ' + waitsOn(d) + (d.seen ? ' · last heard of ' + agoMs(d.seen) : ''))),
    btn('Forget', () => forgetHere({uid: d.uid, name: d.name || 'this device'}), 'ghost small'));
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
    el('div', {class: 'small mute', style: 'padding-bottom:8px'}, 'On the other computer, open Settings → Household to see its address and PIN. Once is enough: your other devices then know it too, without its PIN.'),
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
    me.pin_paused ? el('div', {class: 'small', style: 'padding-bottom:10px'}, me.pin_paused) : null,
    el('div', {class: 'small', style: 'font-weight:600;padding-top:6px;border-top:1px solid var(--line)'}, ds.length ? 'Paired devices' : 'No device is paired'),
    ...ds.map(deviceRow),
    ...(info.others || []).length ? [
      el('div', {class: 'small', style: 'font-weight:600;padding-top:10px;border-top:1px solid var(--line)'}, 'Not connected to this computer yet'),
      ...info.others.map(otherRow)] : []);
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
  ['mirror', 'Mirror', 'Every song in your library, from the other devices while they are reachable.'],
  ['independent', 'Independent', 'What you add here and the songs you download from your other devices. The rest is grey and streams.'],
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
  const input = el('input', {type: 'checkbox', checked: on, 'aria-label': 'Stream originals on metered networks'});
  input.addEventListener('change', async () => {
    const r = await post('/api/stream-prefs', {originals_metered: input.checked});
    if (!r._ok) input.checked = on;
  });
  return [
    el('div', {class: 'opt'}, el('div', {}, el('div', {class: 't'}, 'Stream from first'),
      el('div', {class: 'x'}, firstText + ' A device whose file is above the quality allowed gives way to one at it.')), first),
    el('div', {class: 'opt'}, el('div', {}, el('div', {class: 't'}, 'Stream originals on metered networks'),
      el('div', {class: 'x'}, 'Metered: the phone on mobile data or a Wi-Fi marked metered, or this computer on a hotspot or Low Data Mode. Off, songs play Optimised there: smaller, so they start sooner and stop less. Other networks stream the original, except when only the relay connects the two.')),
      el('label', {class: 'switch'}, input, el('span', {}))),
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
  return el('div', {class: 'opt'}, el('div', {}, el('div', {class: 't'}, 'Cache for streamed songs'),
    el('div', {class: 'x'}, cache.used == null ? 'Usage unavailable' : cacheSize(cache.used) + ' used on this computer')),
    el('div', {class: 'row'}, picker, clearCacheButton(cache.used)));
}

function choiceSeg(now, onPick, label) {
  return el('div', {class: 'seg', role: 'group', 'aria-label': label || 'What this computer keeps'},
    ...CHOICES.map(([k, name]) => el('button', {class: now === k ? 'on' : '', 'aria-pressed': String(now === k), onclick: () => onPick(k)}, name)));
}

function renderLayout(s) {
  const L = s.layout;
  if (!L || !$('layBody')) return;
  const choice = L.choice, look = L.look || {}, formats = L.formats || [];
  const sp = s.stream_prefs;
  const key = [s.stream_cache?.used, s.stream_cache?.limit, JSON.stringify(sp || null), s.role, choice, L.format, L.kept, L.missing, L.above, JSON.stringify(look), JSON.stringify(s.quick || null), s.waiting_songs, s.drive_away, s.mac?.free, (s.fetch || {}).left, (s.fetch || {}).waiting].join('|');
  if (key === layoutKey) return;
  layoutKey = key;
  const cur = CHOICES.find(c => c[0] === choice) || CHOICES[1];
  const curFmt = formats.find(f => f.wire === L.format) || formats[0] || {};
  const left = (s.fetch || {}).left || 0;
  const mirrors = choice !== 'independent';
  fill('layRight', badge(L.missing ? L.missing + ' to come' : 'All here', L.missing ? '' : 'ok'));
  const server = s.role === 'server';
  // 5.2 D17: Linux without a desktop is always the server; the switch is
  // shown, not offered.
  const roleSeg = s.server_only ? badge('The server') : el('div', {class: 'seg', role: 'group', 'aria-label': 'This computer is'},
    ...ROLES.map(([k, label]) => el('button', {class: s.role === k ? 'on' : '', 'aria-pressed': String(s.role === k), onclick: () => setRole(k, choice)}, label)));
  const roleText = (ROLES.find(r => r[0] === s.role) || ROLES[0])[2] + (s.server_only ? ' It has no desktop, so it is always the server.' : '');
  fill('layBody',
    el('div', {class: 'opt', style: 'border-top:0'},
      el('div', {}, el('div', {class: 't'}, 'This computer is'), el('div', {class: 'x'}, roleText)),
      roleSeg),
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'What it keeps'), el('div', {class: 'x'}, cur[2])),
      choiceSeg(choice, k => setChoice(k))),
    el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'Quality'), el('div', {class: 'x'}, qualityText(L, curFmt))),
      qualityPick(L, formats)),
    keepBar(L, s),
    ...quickCopies(s),
    s.stream_cache ? cacheSetting(s.stream_cache) : null,
    ...(sp && !server ? streamPrefs(sp) : []),
    choice === 'independent' ? el('div', {class: 'tiny mute', style: 'padding:6px 0'},
      (L.kept ? L.kept + ' song' + (L.kept === 1 ? '' : 's') + ' chosen' : 'No song is chosen yet') + '. Choose songs in the Library: their ⋯ menu, Download to this computer.') : null,
    L.missing ? el('div', {class: 'tiny mute', style: 'padding:6px 0'},
      left && s.fetch.waiting ? 'They wait: ' + s.fetch.waiting + '.' : left ? 'Getting them now.' : 'They come when a device that has them is reachable.') : null,
    mirrors ? null : el('div', {class: 'opt'},
      el('div', {}, el('div', {class: 't'}, 'Free up space'), el('div', {class: 'x'}, 'Removes music from this computer that another device holds the very same file of, the longest unplayed first. Songs you downloaded from another device or marked “Always keep” stay, and every song stays in your library.')),
      btn('Free up space…', freeUpSheet, '', 'trash')),
    el('div', {class: 'tiny mute', style: 'padding-top:6px'}, 'Each device chooses for itself. Changing this never deletes a song. Songs come over the local network or the cable; streaming covers the rest.'));
}

const songsOf = n => n.toLocaleString() + (n === 1 ? ' song' : ' songs');

function qualityText(L, f) {
  if (!f.wire || f.wire === 'original') return 'Every file as it is.';
  const above = L.above ? ' ' + songsOf(L.above) + ' here ' + (L.above === 1 ? 'is' : 'are') + ' larger than this: Convert copies, in the Library, makes them smaller.' : '';
  return f.subtitle + ', for songs that come from now on. Made from lossless files only: an MP3 or AAC stays as it is.' + above;
}

// Each quality with the room the songs take in it.
function qualityPick(L, formats) {
  const sizes = (L.look || {}).sizes || {};
  const text = f => f.label + (sizes[f.wire] ? ' · ' + size(sizes[f.wire]) : '') + (f.suggested ? ' · suggested' : '');
  const pick = el('select', {'aria-label': 'Quality', onchange: async () => {
    const r = await post('/api/layout', {format: pick.value});
    if (!r._ok) { pick.value = L.format; return; }
    layoutKey = null;
    notify('Songs that come here now: ' + r.format_label);
  }}, ...formats.map(f => el('option', {value: f.wire, selected: f.wire === L.format}, text(f))));
  return pick;
}

// How much of what it keeps is here, and the room it takes.
function keepBar(L, s) {
  const k = L.look || {};
  if (!k.songs) return null;
  const here = k.songs - (k.coming || 0), free = s.mac && s.mac.free;
  return el('div', {style: 'padding:10px 0'},
    el('div', {class: 'bar'}, el('i', {style: 'width:' + Math.round(100 * here / k.songs) + '%'})),
    el('div', {class: 'tiny mute', style: 'padding-top:6px'},
      [size(k.bytes || 0) + ' on this computer', here === k.songs ? 'all ' + songsOf(k.songs) : here.toLocaleString() + ' of ' + songsOf(k.songs), free != null ? size(free) + ' free' : null].filter(Boolean).join(' · ')));
}

// Music on an external drive: a small copy of each song stays on this
// computer's own disk, and plays while the drive is asleep or unplugged.
function quickCopies(s) {
  const q = s.quick || {}, waiting = s.waiting_songs || 0;
  const away = s.drive_away ? el('div', {class: 'small', role: 'status', style: 'padding:8px 0;color:var(--warn)'},
    "The drive with the music isn't connected. " + (q.done ? 'Songs play from their quick copies' : 'Its songs come back with it') +
    (waiting ? ', and ' + songsOf(waiting) + ' that came meanwhile ' + (waiting === 1 ? 'waits' : 'wait') + ' here for it.' : '.')) : null;
  if (!q.offered) return [away];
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
  return [away, el('div', {class: 'opt'},
    el('div', {}, el('div', {class: 't'}, 'Quick copies'),
      el('div', {class: 'x'}, "Your music is on another drive. An Opus copy of each song on this computer's own disk starts at once, and plays while the drive sleeps or is unplugged."),
      how ? el('div', {class: 'tiny mute', style: 'padding-top:4px'}, how) : null),
    el('label', {class: 'switch'}, input, el('span', {})))];
}

// ── Companion or the server (5.0 D2.1) ──

const ROLES = [
  ['companion', 'A Companion', 'A full player, like a bigger phone: songs play and download here, and it sends and streams songs.'],
  ['server', 'The server', 'Always on for the other devices: it keeps music, streams it, downloads and converts when asked. It starts with the computer and stays awake on mains power. Nothing plays here.'],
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
      text.textContent = (CHOICES.find(c => c[0] === pick) || CHOICES[0])[2] + (pick === 'mirror' ? ' Most servers mirror, so every song can stream from it.' : '');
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

async function setChoice(k) {
  const r = await post('/api/layout', {choice: k});
  if (!r._ok) return;
  layoutKey = null;
  notify(k === 'mirror' ? 'Mirror: every song comes here' : 'Independent: marked songs come here; the rest streams');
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
