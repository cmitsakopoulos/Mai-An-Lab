/// Drives on this device and the connected phone (`/js/drives.js`, 5.3):
/// a card for each drive with music, Independent or Mirror, and interactive
/// tools (Check this drive, Clean up, mirror exceptions) with per-song
/// selection and actions.
const uiDrivesJs = r'''
import {el, icon, btn, post, size, notify, remote} from '/js/core.js';
import {app} from '/js/state.js';
import {confirmPrompt, choosePath, section, fold, opened, row, openSheet} from '/js/components.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {formatCard, formatOf} from '/js/format_card.js';
import {shared, dress, flash, marksOf} from '/js/across.js';
import {factsMark, factsBar} from '/js/pages/metadata.js';

export const songsOf = n => n.toLocaleString() + (n === 1 ? ' song' : ' songs');
const ownDiskName = () => {
  const host = (app.S && app.S.name) || 'This computer';
  return (app.S && app.S.places || []).length > 1 ? host + '’s own disk' : host;
};
const nameOf = p => p.name || ownDiskName();
const formatWords = wire => (formatOf(wire) || {label: wire}).label;

// What the controls of a drive offer, asked when it is opened and again when
// its songs or its rule changed.
const offers = new Map();
// Mirror picked on a drive and not started, {of, format}; what a drive
// copies from; and what its lookups found.
const wants = new Map(), froms = new Map(), looks = new Map();
// Persistent UI state for drive tools so redraws never collapse open panels
// or drop song selections.
const toolOpen = new Set(), findOpen = new Set(), pickedIds = new Map(), showAllSet = new Set();
let redrawMine = () => {}, redrawPhone = () => {}, first = true;

const ask = (p, b) => p.card ? askPhone(b, 'keep.drive') : p.phone ? askPhone(b) : post('/api/drives', {...b, key: p.key});
const redrawOf = p => p && p.card ? redrawPhone() : redrawMine();
const sigOf = p => JSON.stringify([p.songs, p.bytes, p.here, p.rule, p.exceptions || 0, (app.S.places || []).map(x => [x.key, x.songs, x.here])]);

async function load(p) {
  const sig = sigOf(p), had = offers.get(p.key);
  if (had && had.sig === sig) return;
  const prevData = had && had.data;
  offers.set(p.key, {sig, data: prevData});
  const r = await ask(p, {do: 'options'});
  const now = offers.get(p.key);
  if (now && now.sig === sig) {
    if (r._ok) {
      const sameOffers = prevData && JSON.stringify({...prevData, look: null}) === JSON.stringify({...r, look: null});
      now.data = r;
      seen(p, r.look || {});
      if (!sameOffers) redrawOf(p);
    } else {
      offers.delete(p.key);
    }
  }
}

/// What of this computer's drives is drawn anew when it changes.
/// Stream cache and streamed bytes are rounded to 10 MB so playback doesn't re-render drives.
export const drivesSig = s => JSON.stringify([
  (s.places || []).map(p => ({...p, streamed: p.streamed != null ? Math.floor(p.streamed / 1e7) : null})),
  s.receive_dir,
  s.stream_cache ? {limit: s.stream_cache.limit, used: Math.floor((s.stream_cache.used || 0) / 1e7)} : null,
  s.waiting_songs,
  s.role,
  (s.layout || {}).kept,
  (s.layout || {}).look,
  (s.fetch || {}).left,
  (s.fetch || {}).waiting,
]);

// ── How full, and of what ──

/// "61 / 931 GB".
function room(p) {
  if (!p.total) return null;
  const total = size(p.total), used = size(p.total - p.free), unit = total.slice(-3);
  return (used.endsWith(unit) ? used.slice(0, -3) : used) + ' / ' + total;
}

/// "Mostly FLAC", "Opus", "FLAC and MP3".
function kinds(p) {
  const all = Object.entries(p.types || {}).map(([t, n]) => [t === 'OPUS' ? 'Opus' : t, n]), sum = all.reduce((n, [, x]) => n + x, 0);
  if (!all.length) return '';
  return all.length === 1 ? all[0][0] : all[0][1] / sum > .6 ? 'Mostly ' + all[0][0] : all[0][0] + ' and ' + all[1][0];
}

function summary(all) {
  const on = all.filter(p => p.here && p.total), off = all.filter(p => !p.here);
  const total = on.reduce((n, p) => n + p.total, 0), free = on.reduce((n, p) => n + p.free, 0), music = on.reduce((n, p) => n + p.bytes, 0);
  return el('div', {class: 'dr-sum'},
    el('div', {class: 'dr-sum-t'}, el('b', {}, size(music)), ' of music', el('span', {}, size(free) + ' free of ' + size(total))),
    el('div', {class: 'room', role: 'img', 'aria-label': on.map(p => nameOf(p) + ', ' + size(p.bytes)).join('; ')},
      ...on.map((p, i) => p.bytes ? el('i', {class: 'd' + i % 4, style: 'width:' + Math.max(.8, 100 * p.bytes / total) + '%'}) : null),
      el('i', {class: 'other', style: 'width:' + 100 * Math.max(0, total - free - music) / total + '%'})),
    el('div', {class: 'room-k'}, ...on.map((p, i) => p.bytes ? el('span', {}, el('i', {class: 'd' + i % 4}), nameOf(p) + ' ', el('b', {}, size(p.bytes))) : null),
      total - free - music > 1e9 ? el('span', {}, el('i', {class: 'other'}), 'Other files ', el('b', {}, size(total - free - music))) : null),
    off.length ? el('div', {class: 'x'}, off.map(nameOf).join(', ') + (off.length === 1 ? ' isn’t' : ' aren’t') + ' connected, and not counted here.') : null);
}

// ── A drive ──

/// This computer's drives, for [s].
export function driveRows(s, again) {
  if (again) redrawMine = again;
  const all = s.places || [];
  if (!all.length) return [];
  // With one drive there is nothing to pick from: it is open.
  if (first) { first = false; if (all.length === 1) opened.add('drive-' + all[0].key); }
  return [
    all.length > 1 ? summary(all) : null,
    coming(s),
    ...all.map(p => driveRow(p, s)),
    all.length > 1 && all.every(p => p.key) ? newSongs(all) : null,
  ];
}

/// Which drive the songs this computer gets are saved on.
function newSongs(all) {
  const now = all.find(p => p.into) || {};
  const pick = el('select', {'aria-label': 'New songs go to', onchange: async () => {
    const r = await ask(all.find(p => p.key === pick.value), {do: 'receive'});
    if (!r._ok) pick.value = now.key;
  }}, ...all.filter(p => p.here || p.into).map(p => el('option', {value: p.key, selected: !!p.into}, nameOf(p))));
  return row(null, 'New songs go to', 'Downloaded, or sent here', pick);
}

// ── The phone's ──

let phone = null, phoneAt = 0, phoneOf = null, phoneSigStr = '';

export const phoneDriveSig = () => phoneSigStr;
export const phoneDriveName = () => (phone && phone.name) || phoneOf || '';

/// Polls the connected phone's drive state periodically without constructing
/// any DOM nodes unless something actually changed.
export function pollPhoneDrive(s, again) {
  if (again) redrawPhone = again;
  if (!rpcCan(s, 'keep.drive')) {
    if (phone || phoneSigStr) { phone = null; phoneAt = 0; phoneSigStr = ''; }
    return;
  }
  if (phoneOf !== app.live.name) {
    phone = null; phoneAt = 0; phoneSigStr = ''; phoneOf = app.live.name;
    offers.delete('phone'); looks.delete('phone');
  }
  if (!document.hidden && Date.now() - phoneAt > 15000) readPhone();
}

/// Builds the connected phone's drive card (call only when [phoneDriveSig] changed).
export function phoneDrive(s, again) {
  pollPhoneDrive(s, again);
  return phone ? driveRow(phone, s) : null;
}

async function readPhone() {
  phoneAt = Date.now();
  try {
    takePhone(await rpcCall('keep.drive', {}, {timeoutMs: 10000}));
  } catch (_) { /* It is asked again. */ }
}

function takePhone(facts) {
  const free = facts.free != null ? Math.floor(facts.free / 1e8) * 1e8 : undefined;
  const streamed = facts.streamed != null ? Math.floor(facts.streamed / 1e7) * 1e7 : undefined;
  const now = {...facts, ...(free != null ? {free} : {}), ...(streamed != null ? {streamed} : {}), name: app.live ? app.live.name : phoneOf, card: true};
  const nextSig = JSON.stringify(now);
  if (nextSig === phoneSigStr) return;
  phone = now;
  phoneSigStr = nextSig;
  redrawPhone();
}

/// What is going on there, in a few words, or what it holds.
function doing(p) {
  const w = p.work || {}, left = (w.left || 0) + (p.jobs || []).reduce((n, j) => n + j.left, 0);
  if (left && p.here) return w.waits ? songsOf(left) + ' still to come' : 'Copying · ' + songsOf(left) + ' left';
  if (p.exceptions) return p.exceptions.toLocaleString() + (p.exceptions === 1 ? ' exception' : ' exceptions');
  return '';
}

function driveRow(p, s) {
  const id = 'drive-' + p.key, own = p.key === 'own', open = opened.has(id);
  if (open) load(p);
  const d = fold(id, {
    lead: el('div', {class: 'thumb acc' + (p.here ? '' : ' off')}, icon(p.card ? 'phone' : own ? 'mac' : 'disk')), title: nameOf(p),
    sub: p.looking ? 'Looking at its songs…' : [kinds(p), p.songs ? songsOf(p.songs) : p.card ? 'No songs yet: they all stream' : 'No music yet', doing(p)].filter(Boolean).join(' · '),
    right: p.here ? room(p) || (p.bytes ? size(p.bytes) : null) : el('span', {class: 'place-off'}, 'Not connected'),
    onOpen: () => load(p),
  }, ...(p.key ? controls(p, s) : details(p, s)));
  d.classList.add('drive');
  // One open at a time, so the next one is never pushed out of sight.
  d.addEventListener('toggle', () => {
    if (d.open && d.parentElement) for (const o of d.parentElement.querySelectorAll(':scope>.drive[open]')) if (o !== d) o.open = false;
  });
  return d;
}

const ruleOf = p => p.rule || {from: 'chosen', format: 'original'};
/// What it mirrors now.
const mirrored = p => ruleOf(p).from === 'chosen' ? null : ruleOf(p).of || 'all';

function controls(p, s) {
  const w = p.work || {}, tools = p.here && (!p.card || p.tools);
  const mirror = mirrored(p) != null || wants.has(p.key);
  const say = el('div', {class: 'dr-say'}, modeText(p, mirror));
  const own = side(!mirror, () => ownRows(p, s, tools)), other = side(mirror, () => mirrorRows(p, s));
  const seg = el('div', {class: 'seg', role: 'group', 'aria-label': 'What ' + nameOf(p) + ' holds'},
    ...[['Independent', false], ['Mirror', true]].map(([name, is]) => el('button', {type: 'button', class: is === mirror ? 'on' : '', 'aria-pressed': String(is === mirror), onclick: () => turn(is)}, name)));
  // In place, so the one folds away as the other opens.
  const turn = async to => {
    if (to === (mirrored(p) != null || wants.has(p.key))) return;
    if (to) wants.set(p.key, {}); else wants.delete(p.key);
    [...seg.children].forEach((b, i) => { b.classList.toggle('on', !!i === to); b.setAttribute('aria-pressed', String(!!i === to)); });
    say.textContent = modeText(p, to);
    if (to) other.fill(); else own.fill();
    own.show(!to); other.show(to);
    if (!to && mirrored(p) != null) await setRule(p, {from: 'chosen'});
  };
  return [
    p.here ? null : el('div', {class: 'dr-say', role: 'status'}, awayText(s, p)),
    el('div', {class: 'dr-mode'}, seg, say),
    own.node, other.node,
    ...(p.jobs || []).map(j => row(null, j.title, (j.total - j.left).toLocaleString() + ' of ' + songsOf(j.total) + ' copied · ' + j.format,
      btn('Stop', () => ask(p, {do: 'cancel', id: j.id}), 'ghost'))),
    w.failed ? el('div', {class: 'dr-say', role: 'status'}, songsOf(w.failed) + ' couldn’t be copied, and will be tried again.') : null,
    ...immutable(p),
    tools ? lookRow(p, 'check', 'Check this drive', 'Damaged, missing, doubles, lossy, and mirror exceptions') : null,
    fold(p.key + '-more', {title: 'Details'}, ...details(p, s)),
  ];
}

const modeText = (p, mirror) => mirror ? 'Holds every song of what it mirrors, new ones too. Deletes nothing.' + (p.comes ? ' They come on ' + p.comes + ', never over mobile data.' : '')
  : p.card ? 'Holds the songs you download. The rest streams.' : 'Holds the songs you put here.';

/// The rows of one mode, drawn once they are needed.
function side(on, rows) {
  const body = el('div', {}), node = el('div', {class: 'dr-side' + (on ? ' on' : ''), inert: !on}, body);
  const fill = () => body.replaceChildren(...rows().filter(Boolean));
  if (on) fill();
  return {node, fill, show: yes => { node.classList.toggle('on', yes); node.inert = !yes; }};
}

async function setRule(p, b) {
  const r = await ask(p, {do: 'rule', ...b});
  if (r._ok) Object.assign(p, {rule: r.rule, rule_label: r.rule_label, format_label: r.format_label, lists: r.lists, work: r.work, partly: r.partly, exceptions: r.exceptions});
  if (r._ok && p.card) phoneAt = 0;
  redrawOf(p);
  return r._ok;
}

// ── Independent ──

function ownRows(p, s, tools) {
  const w = p.work || {}, o = (offers.get(p.key) || {}).data;
  return [
    qualityRow(p, s, ruleOf(p).format),
    w.left ? el('div', {class: 'dr-say', role: 'status'}, songsOf(w.left) + ' still to come' + (w.waits ? ': ' + w.waits : '')) : null,
    p.here && o ? copyHere(p, o) : null,
    tools ? lookRow(p, 'clean', 'Clean up', 'Finds songs that are also elsewhere') : null,
  ];
}

function copyHere(p, o) {
  const from = [...(o.sources || []).filter(x => x.songs).map(x => [x.of, x.name, x.songs]), ['all', 'The whole library', o.library || 0]];
  const id = p.key + '-copy', format = ruleOf(p).format, slot = el('div', {});
  let what = (from.find(f => f[0] === froms.get(p.key)) || from[0])[0];
  const draw = () => slot.replaceChildren(sizeRow(p, what, format, {label: 'Copy', as: true}, async () => {
    const r = await ask(p, {do: 'once', what, format});
    if (r._ok) { opened.delete(id); notify('Copying ' + songsOf(r.songs) + ' to ' + nameOf(p)); if (p.card) phoneAt = 0; redrawOf(p); }
  }));
  const pick = el('select', {'aria-label': 'Copy from', onchange: () => { what = pick.value; froms.set(p.key, what); draw(); }},
    ...from.map(([v, name, n]) => el('option', {value: v, selected: v === what}, name + ' (' + songsOf(n) + ')')));
  // Counted only once it is opened.
  const d = fold(id, {title: 'Copy songs here', onOpen: draw}, row(null, 'From', '', pick), slot);
  if (opened.has(id)) draw();
  return d;
}

/// What the copies would take, and the button that starts them.
function sizeRow(p, what, format, {label, as, more}, go) {
  const t = el('div', {class: 't', role: 'status'}, 'Counting…'), x = el('div', {class: 'x'});
  const start = btn(label, async () => { start.disabled = true; await go(); }, 'primary');
  start.disabled = true;
  (async () => {
    const r = await ask(p, {do: 'once', check: true, what, format});
    if (!r._ok) { t.textContent = 'Couldn’t count the songs'; return; }
    t.textContent = !r.songs ? 'All of them are here already'
      : (more || r.have ? r.songs.toLocaleString() + ' more' : songsOf(r.songs)) + ', ' + size(r.bytes) + (as ? ' as ' + formatWords(format) : '');
    x.textContent = [r.full ? 'Only ' + size(r.free) + ' is free. Pick a smaller quality.' : '', r.passed ? songsOf(r.passed) + ' with no lossless file stay out' : ''].filter(Boolean).join(' ');
    x.classList.toggle('bad', !!r.full);
    // A mirror starts also when all is here: new songs come from then on.
    start.disabled = !!r.full || !r.songs && !!as;
  })();
  return el('div', {class: 'opt dr-start'}, el('div', {}, t, x), el('div', {class: 'btns'}, start));
}

// ── Mirror ──

function mirrorRows(p, s) {
  const o = (offers.get(p.key) || {}).data, want = wants.get(p.key) || {}, now = mirrored(p), w = p.work || {};
  const sources = ((o || {}).sources || []).filter(x => !x.follows || x.of === now);
  if (o && want.of === undefined && now == null) want.of = sources.length ? sources[0].of : 'all';
  const of = want.of ?? now ?? 'all', format = want.format ?? ruleOf(p).format;
  const changed = now == null || of !== now || !!p.partly;
  const set = b => { wants.set(p.key, {...want, of, ...b}); redrawOf(p); };
  const pick = el('select', {'aria-label': 'Mirror of', onchange: () => set({of: pick.value})},
    el('option', {value: 'all', selected: of === 'all'}, 'The whole library' + (o ? ' (' + songsOf(o.library || 0) + ')' : '')),
    ...sources.map(x => el('option', {value: x.of, selected: x.of === of}, x.name + (x.songs ? ' (' + songsOf(x.songs) + ')' : ''))),
    !o && of !== 'all' ? el('option', {value: of, selected: true}, (p.rule_label || '').replace('Mirror of ', '')) : null);
  return [
    row(null, 'Mirror of', '', pick),
    qualityRow(p, s, format, changed ? f => set({format: f}) : null),
    !changed ? row(null, p.looking ? 'Counting its songs…' : w.left ? songsOf(w.left) + ' left to copy' : 'Up to date', w.left ? w.waits : '')
      : !o ? null : sizeRow(p, of, format, {label: 'Start', more: p.partly}, async () => {
        wants.delete(p.key);
        await setRule(p, {from: of === 'all' ? 'all' : 'same', ...(of === 'all' ? {} : {of}), ...(p.fixed ? {} : {format})});
      }),
  ];
}

// ── Quality, and Immutable ──

const kept = p => p.fixed === 'lossless' ? 'Lossless only' : 'Stays ' + p.format_label;

/// The quality [value]. [pending] hears of another one while the mirror it is
/// for isn't started.
function qualityRow(p, s, value, pending) {
  if (p.fixed) return row(null, 'Quality', '', el('span', {class: 'small mute'}, kept(p)));
  const rule = ruleOf(p), copied = mirrored(p) != null || (rule.playlists || []).length > 0, o = (offers.get(p.key) || {}).data || {};
  const own = p.into && !p.card;
  const d = fold(p.key + '-quality', {title: 'Quality', sub: pending || copied ? null : 'For the songs that come here', right: formatWords(value)},
    formatCard({value, offers: qualities(p), usual: o.usual || (own && s.role === 'server' ? 'original' : shared('smaller_format')), wait: pending ? 300 : 900,
      marks: own && !pending ? is => marksOf('keep_quality', value, is) : null,
      onPick: async format => {
        if (pending) return pending(format);
        if (copied && p.songs && !await confirmPrompt({
          title: 'Make the copies here again as ' + formatWords(format) + '?',
          message: 'The copies Mai An made here are made again, one song at a time. Your own files stay as they are.',
          confirm: 'Make them again'})) return false;
        return setRule(p, {format});
      }}));
  // The devices that keep another quality, on the card when asked for.
  if (own && !pending) dress(d.firstChild, 'keep_quality', {value, words: formatWords, show: () => { d.open = true; flash(d); }});
  return d;
}

function immutable(p) {
  const set = async accepts => {
    const r = await ask(p, {do: 'fixed', accepts});
    if (r._ok) Object.assign(p, {fixed: r.fixed || null, rule: r.rule || p.rule, format_label: r.format_label || p.format_label});
    if (r._ok && p.card) phoneAt = 0;
    redrawOf(p);
  };
  const input = el('input', {type: 'checkbox', checked: !!p.fixed, 'aria-label': 'Immutable', onchange: () => set(input.checked ? 'auto' : null)});
  const sw = el('label', {class: 'opt', style: 'cursor:pointer', title: 'No file here is converted, and no song comes in another quality, whatever you choose elsewhere. You can still add songs, delete them and edit their details.'},
    el('div', {}, el('div', {class: 't'}, 'Immutable'), el('div', {class: 'x'}, 'The quality of this drive never changes')), el('span', {class: 'switch'}, input, el('span', {})));
  if (!p.fixed || (p.accepts || []).length < 2) return [sw];
  const takes = [['lossless', 'Lossless'], ['quality', ruleOf(p).format === 'original' ? 'Any original' : p.format_label]];
  return [sw, el('div', {class: 'dr-under'}, row(null, 'Accepts', p.fixed === 'lossless' ? 'A song with no lossless file goes to another drive' : '',
    el('div', {class: 'seg', role: 'group', 'aria-label': 'Accepts'}, ...takes.map(([k, name]) => el('button', {type: 'button', class: p.fixed === k ? 'on' : '', 'aria-pressed': String(p.fixed === k), onclick: () => { if (p.fixed !== k) set(k); }}, name)))))];
}

// ── Clean up, Check this drive, and Mirror Exceptions ──

const filesOf = n => n.toLocaleString() + (n === 1 ? ' file' : ' files');
const timers = new Map();
const toolKey = (p, what) => p.key + ':' + what;

/// Takes in what the lookups of [p] say, and asks again while one runs.
function seen(p, l) {
  looks.set(p.key, l || {});
  for (const what of ['clean', 'check']) {
    if (l && l[what] && l[what].running) toolOpen.add(toolKey(p, what));
  }
  for (const wrap of document.querySelectorAll('.dr-tool')) {
    if (wrap.dataset.of === p.key) paintTool(p, wrap);
  }
  clearTimeout(timers.get(p.key));
  if (!Object.values(l || {}).some(x => x && x.running)) return;
  timers.set(p.key, setTimeout(async () => {
    if (!document.querySelector('.dr-tool[data-of="' + CSS.escape(p.key) + '"]')) { offers.delete(p.key); return; }
    const r = await ask(p, {do: 'looked'});
    seen(p, r._ok ? r : {});
  }, 600));
}

function lookData(p, what) {
  const all = looks.get(p.key) || {};
  if (what === 'check' && !all.check && all.exceptions) {
    return {what: 'check', running: false, result: {seen: p.songs || 0, exceptions: all.exceptions}};
  }
  return all[what] || null;
}

function toolSummaryBadge(p, what, l) {
  if (l && l.running) return l.total ? l.done.toLocaleString() + ' / ' + l.total.toLocaleString() : 'Running…';
  if (l && l.failed) return 'Stopped';
  if (what === 'clean' && l && l.result) {
    return l.result.files ? filesOf(l.result.files) + ' · ' + size(l.result.bytes) : 'Nothing to clean';
  }
  if (what === 'check') {
    const r = l && l.result;
    if (r) {
      const n = ['exceptions', 'damaged', 'missing', 'doubles', 'lossy'].reduce((a, k) => a + ((r[k] && r[k].n) || 0), 0);
      if (n) return n.toLocaleString() + (n === 1 ? ' item' : ' items');
      return l.at ? 'All good · ' + ago(l.at) : 'All good';
    }
    if (p.exceptions) return p.exceptions.toLocaleString() + (p.exceptions === 1 ? ' exception' : ' exceptions');
  }
  return '';
}

function lookRow(p, what, title, text) {
  const tk = toolKey(p, what);
  const isOpen = toolOpen.has(tk);
  const end = el('div', {class: 'end small mute'});
  const box = el('div', {class: 'fr-body dr-look'});
  box.dataset.of = p.key; box.dataset.what = what;
  const d = el('details', {class: 'fr dr-tool' + (isOpen ? ' was-open' : ''), open: isOpen},
    el('summary', {}, el('div', {class: 't'}, el('b', {}, title), el('small', {}, text)), end),
    box);
  d.dataset.of = p.key; d.dataset.what = what;
  d.addEventListener('toggle', async () => {
    if (!d.isConnected) return;
    d.classList.remove('was-open');
    if (!d.open) {
      toolOpen.delete(tk);
      return;
    }
    toolOpen.add(tk);
    const l = lookData(p, what);
    // If results or a running check exist, open without restarting a full scan.
    if (l && (l.running || l.result || l.failed)) {
      paintTool(p, d);
      return;
    }
    paintTool(p, d);
    const r = await ask(p, {do: 'look', what});
    if (r._ok) seen(p, r);
    else { toolOpen.delete(tk); d.open = false; paintTool(p, d); }
  });
  paintTool(p, d);
  return d;
}

function paintTool(p, d) {
  const what = d.dataset.what, tk = toolKey(p, what), l = lookData(p, what);
  const end = d.querySelector(':scope > summary .end'), box = d.querySelector(':scope > .dr-look');
  if (end) end.textContent = toolSummaryBadge(p, what, l);
  const open = toolOpen.has(tk);
  if (d.open !== open) {
    if (open) d.classList.remove('was-open');
    d.open = open;
  }
  if (!open) return;
  paintLook(p, box, l);
}

/// Draws one lookup inside [box]. While running, rows stay in place so only
/// new songs slide in.
function paintLook(p, box, l) {
  const what = box.dataset.what, tk = toolKey(p, what);
  const had = new Map([...box.querySelectorAll('.dr-song')].map(n => [n.dataset.k, n]));
  const close = () => { toolOpen.delete(tk); const d = box.closest('.dr-tool'); if (d) { d.open = false; paintTool(p, d); } };
  const rerun = async () => {
    const r = await ask(p, {do: 'look', what});
    if (r._ok) seen(p, r);
  };
  if (!l) {
    return box.replaceChildren(el('div', {class: 'dr-look-top'},
      el('span', {class: 'x'}, 'Starting…'),
      btn('Close', close, 'ghost')));
  }
  if (l.failed) {
    return box.replaceChildren(
      el('div', {class: 'dr-say'}, l.failed),
      el('div', {class: 'dr-pick-acts'}, btn('Try again', rerun, 'ghost', 'refresh'), btn('Close', close, 'ghost')));
  }
  if (!l.running) {
    return box.replaceChildren(...(l.result ? (what === 'clean' ? cleaned(p, l.result, {close, rerun}) : checked(p, l, {close, rerun})) : [btn('Close', close, 'ghost')]));
  }
  const list = box.querySelector('.dr-songs') || el('div', {class: 'dr-songs'});
  const now = [...(l.rows || [])].reverse().map(r => {
    const k = r.title + ' ' + r.artist, ok = r.marks.some(m => m.ok), n = had.get(k);
    if (n) return n;
    const made = el('div', {class: 'dr-song' + (had.size ? ' new' : '')}, factsMark(ok ? 'on' : ''), el('div', {},
      el('div', {class: 'ell'}, r.title + ' – ' + r.artist),
      el('div', {class: 'dr-marks'}, ...r.marks.map(m => el('span', {class: m.ok ? 'ok' : ''}, m.name + (m.ok ? ' ✓' : ' –'))))));
    made.dataset.k = k;
    return made;
  });
  list.replaceChildren(...now);
  const old = box.querySelector('.bar'), bar = factsBar(l.done, l.total, 'Songs checked');
  const text = l.total ? l.done.toLocaleString() + ' of ' + songsOf(l.total) : 'Getting the songs…';
  if (old) { old.firstChild.style.width = bar.firstChild.style.width; old.setAttribute('aria-valuenow', l.done); box.querySelector('.dr-far span').textContent = text; return; }
  box.replaceChildren(bar, el('div', {class: 'dr-far small mute'}, el('span', {}, text), btn('Stop', async () => { const r = await ask(p, {do: 'stop'}); if (r._ok) seen(p, r); }, 'ghost')), list);
}

// ── Selectable song list & action bar ──

function getPicked(selKey, songs, defaultAll = true) {
  const valid = new Set(songs.map(s => s.id).filter(x => x != null));
  let set = pickedIds.get(selKey);
  if (!set) {
    set = new Set(defaultAll ? valid : []);
    pickedIds.set(selKey, set);
  } else {
    for (const id of [...set]) if (!valid.has(id)) set.delete(id);
  }
  return set;
}

const whyText = (s, sourceName) => {
  if (s.why === 'lossy_for_lossless') return 'Lossy · ' + sourceName + ' takes lossless only';
  if (s.why === 'source_away') return 'Waiting for ' + sourceName;
  if (s.why === 'not_on_source') return 'Not on ' + sourceName;
  return '';
};

/// Renders a selectable list of songs with Select all/none, per-song Library
/// and Soulseek search shortcuts, and a reactive action bar.
function selectableSongs({selKey, songs, total, defaultAll = true, chipOf, actionsOf, allowSearch = false}) {
  const list = (songs || []).filter(Boolean);
  if (!list.length) return el('div', {class: 'x'}, 'No individual song rows to select.');
  const hasIds = list.every(s => s.id != null);
  const picked = hasIds ? getPicked(selKey, list, defaultAll) : new Set();
  const root = el('div', {});

  const draw = () => {
    const selected = hasIds ? list.filter(s => picked.has(s.id)) : list;
    const allChecked = hasIds && list.length > 0 && selected.length === list.length;
    const someChecked = hasIds && selected.length > 0 && selected.length < list.length;
    const selBytes = selected.reduce((n, s) => n + (s.size || 0), 0);

    const master = el('input', {type: 'checkbox', checked: allChecked});
    master.indeterminate = someChecked;
    master.addEventListener('change', () => {
      if (master.checked) list.forEach(s => picked.add(s.id));
      else picked.clear();
      draw();
    });

    const bar = hasIds ? el('div', {class: 'dr-sel-bar'},
      el('label', {}, master, allChecked ? 'All selected' : 'Select all'),
      el('span', {}, selected.length + ' of ' + list.length + ' selected' + (selBytes ? ' · ' + size(selBytes) : ''))) : null;

    const expanded = showAllSet.has(selKey);
    const shown = expanded ? list : list.slice(0, 30);
    const rows = shown.map(s => {
      const checked = hasIds && picked.has(s.id);
      const cb = hasIds ? el('input', {type: 'checkbox', checked, onclick: e => e.stopPropagation(), onchange: () => {
        if (cb.checked) picked.add(s.id); else picked.delete(s.id);
        draw();
      }}) : null;
      const chip = chipOf ? chipOf(s) : (s.type ? {text: s.type + (s.size ? ' · ' + size(s.size) : '')} : null);
      const qBtns = el('div', {class: 'dr-pick-q', onclick: e => e.stopPropagation()},
        btn('', () => app.libSearch && app.libSearch(s.title), 'ghost icon', 'note'),
        (allowSearch || s.lossless === false) ? btn('', () => app.searchOnline && app.searchOnline((s.artist ? s.artist + ' ' : '') + s.title), 'ghost icon', 'search') : null);
      qBtns.children[0].title = 'Show in Library';
      if (qBtns.children[1]) qBtns.children[1].title = 'Search lossless on Soulseek';
      const r = el('div', {class: 'dr-pick-row', onclick: () => {
        if (!hasIds) return;
        if (picked.has(s.id)) picked.delete(s.id); else picked.add(s.id);
        draw();
      }},
        cb,
        el('div', {class: 'dr-pick-info'},
          el('b', {class: 'ell'}, s.title || 'Untitled'),
          el('small', {class: 'ell'}, s.artist || 'Unknown artist')),
        chip ? el('span', {class: 'dr-chip' + (chip.tone ? ' ' + chip.tone : '')}, chip.text) : null,
        qBtns);
      return r;
    });

    const more = !expanded && list.length > 30
      ? el('button', {type: 'button', class: 'ghost small', style: 'margin-top:6px', onclick: () => { showAllSet.add(selKey); draw(); }}, 'Show all ' + list.length + (total > list.length ? ' listed (' + total.toLocaleString() + ' total)' : ''))
      : total > list.length
        ? el('div', {class: 'x', style: 'margin-top:4px'}, 'Showing first ' + list.length + ' of ' + total.toLocaleString())
        : null;

    const acts = actionsOf ? actionsOf(selected, () => { pickedIds.delete(selKey); }) : [];
    root.replaceChildren(
      bar,
      el('div', {class: 'dr-pick-list'}, ...rows),
      more,
      acts.filter(Boolean).length ? el('div', {class: 'dr-pick-acts'}, ...acts.filter(Boolean)) : null);
  };
  draw();
  return root;
}

async function refreshLook(p) {
  const now = await ask(p, {do: 'looked'});
  if (now._ok) seen(p, now);
  offers.delete(p.key);
  redrawOf(p);
}

async function deleteSelected(p, selected, resetSel, onAfter) {
  if (!selected.length) return;
  const onlyHere = selected.filter(s => s.only_here || s.elsewhere === false).length;
  const label = 'Delete ' + filesOf(selected.length);
  const ok = await confirmPrompt({
    title: label + ' from ' + nameOf(p) + '?',
    message: onlyHere
      ? (onlyHere === selected.length ? 'None of these songs have a copy on any other drive or device. Deleting them removes their only files.'
        : onlyHere.toLocaleString() + ' of these songs have no copy on any other drive or device.')
      : 'These files are deleted from ' + nameOf(p) + '. Copies on other drives or devices stay.',
    confirm: label,
    danger: true,
  });
  if (!ok) return;
  const r = await ask(p, {do: 'delete', ids: selected.map(s => s.id)});
  if (!r._ok) return;
  resetSel();
  notify('Deleted ' + filesOf(r.done || 0) + (r.bytes ? ' (' + size(r.bytes) + ')' : ''));
  if (onAfter) await onAfter(); else await refreshLook(p);
}

async function sendSelected(p, selected, targetKey, targetName, move, resetSel, onAfter) {
  if (!selected.length) return;
  if (move) {
    const ok = await confirmPrompt({
      title: 'Move ' + songsOf(selected.length) + ' to ' + targetName + '?',
      message: 'Each file is copied to ' + targetName + ' and verified first, then removed from ' + nameOf(p) + '. If ' + nameOf(p) + ' mirrors ' + targetName + ', its mirror copy is made in the background.',
      confirm: 'Move to ' + targetName,
    });
    if (!ok) return;
  }
  const r = await ask(p, {do: 'send', ids: selected.map(s => s.id), to: targetKey, move});
  if (!r._ok) return;
  resetSel();
  const verb = move ? 'Moved ' + songsOf(r.moved || 0) : 'Copied ' + songsOf(r.copied || 0);
  const extra = [r.skipped ? r.skipped + ' skipped (not lossless)' : null, (r.errors || []).length ? r.errors[0] : null].filter(Boolean).join(' · ');
  notify(verb + ' to ' + (r.target || targetName) + (extra ? ' · ' + extra : ''), {kind: (r.errors || []).length ? 'problem' : 'confirm'});
  if (onAfter) await onAfter(); else await refreshLook(p);
}

function cleaned(p, r, {close, rerun}) {
  const shut = () => {
    const {clean, ...rest} = looks.get(p.key) || {};
    toolOpen.delete(toolKey(p, 'clean'));
    pickedIds.delete(p.key + ':clean');
    seen(p, rest);
  };
  const unsure = r.unsure ? el('div', {class: 'x'}, filesOf(r.unsure) + ' more may be elsewhere too, but that copy hasn’t been checked yet.') : null;
  if (!r.files) {
    return [
      el('div', {class: 'dr-look-top'},
        el('b', {}, 'Nothing to clean up'),
        el('div', {class: 'btns'}, btn('Scan again', rerun, 'ghost', 'refresh'), btn('Close', close, 'ghost'))),
      unsure,
    ].filter(Boolean);
  }
  return [
    el('div', {class: 'dr-look-top'},
      el('b', {}, filesOf(r.files) + ', ' + size(r.bytes) + ', also on ' + Object.keys(r.where || {}).join(', ')),
      el('div', {class: 'btns'}, btn('Scan again', rerun, 'ghost', 'refresh'), btn('Close', close, 'ghost'))),
    unsure,
    selectableSongs({
      selKey: p.key + ':clean',
      songs: r.songs,
      total: r.files,
      defaultAll: true,
      actionsOf: (sel, resetSel) => {
        const del = btn('Delete ' + filesOf(sel.length), async () => {
          const ok = await confirmPrompt({
            title: 'Delete ' + filesOf(sel.length) + ' from ' + nameOf(p) + '?',
            message: 'Each selected file is checked once more first. The songs stay in your library.',
            confirm: 'Delete ' + filesOf(sel.length),
            danger: true,
          });
          if (!ok) return;
          const body = sel.every(s => s.id != null) ? {do: 'clean', ids: sel.map(s => s.id)} : {do: 'clean'};
          const d = await ask(p, body);
          if (!d._ok) return;
          resetSel();
          notify('Freed ' + size(d.bytes) + ((d.failed || []).length ? '. ' + d.failed[0] : d.kept ? '. ' + filesOf(d.kept) + ' kept' : ''), {kind: (d.failed || []).length ? 'problem' : 'confirm'});
          await refreshLook(p);
        }, 'danger');
        del.disabled = !sel.length;
        return [del, btn('Dismiss', shut, 'ghost')];
      },
    }),
  ].filter(Boolean);
}

const ago = at => {
  const day = t => Math.floor((t - new Date(t).getTimezoneOffset() * 6e4) / 864e5), n = day(Date.now()) - day(at);
  return n < 1 ? 'today' : n === 1 ? 'yesterday' : n + ' days ago';
};

/// Renders the selectable song list & actions for a mirror exceptions block,
/// shared between Check this drive and Tools → Diagnostics.
export function renderExceptionsPanel(exc, {drive, onDone} = {}) {
  const p = drive || {key: exc.drive_key, name: exc.drive_name, here: true};
  const srcName = exc.source_name || 'the mirrored drive';
  return selectableSongs({
    selKey: 'exc:' + exc.drive_key + ':' + exc.source_key,
    songs: exc.songs,
    total: exc.n,
    defaultAll: true,
    allowSearch: true,
    chipOf: s => {
      const reason = whyText(s, srcName);
      return {
        text: [s.type, s.size ? size(s.size) : null, reason].filter(Boolean).join(' · '),
        tone: s.can_move ? 'ok' : 'warn',
      };
    },
    actionsOf: (sel, resetSel) => {
      const movable = sel.filter(s => s.can_move);
      const lossy = sel.filter(s => !s.lossless);
      const acts = [];
      if (exc.source_here) {
        const mv = btn('Move ' + (movable.length || '') + ' to ' + srcName, () => sendSelected(p, movable, exc.source_key, srcName, true, resetSel, onDone), 'primary', 'arrow');
        mv.disabled = !movable.length;
        const cp = btn('Copy to ' + srcName, () => sendSelected(p, movable, exc.source_key, srcName, false, resetSel, onDone), 'ghost', 'copy');
        cp.disabled = !movable.length;
        acts.push(mv, cp);
      }
      if (lossy.length) {
        const srch = btn('Search lossless', () => {
          const s = lossy[0];
          if (app.searchOnline) app.searchOnline((s.artist ? s.artist + ' ' : '') + s.title);
        }, 'ghost', 'search');
        acts.push(srch);
      }
      const del = btn('Delete ' + filesOf(sel.length), () => deleteSelected(p, sel, resetSel, onDone), 'ghost danger', 'trash');
      del.disabled = !sel.length;
      acts.push(del);
      return acts;
    },
  });
}

function checked(p, l, {close, rerun}) {
  const r = l.result, kinds = ['exceptions', 'damaged', 'missing', 'doubles', 'lossy'].filter(k => r[k]);
  const otherDrives = (app.S && app.S.places || []).filter(o => o.key && o.key !== p.key && o.here);
  const fix = async (what, sel, resetSel) => {
    if (!sel.length) return;
    const gone = 'Delete ' + filesOf(sel.length);
    if (what === 'doubles' && !await confirmPrompt({title: gone + ' from ' + nameOf(p) + '?', message: 'The better file of each song stays.', confirm: gone, danger: true})) return;
    const body = {do: 'mend', what, ...(sel.every(s => s.id != null) ? {ids: sel.map(s => s.id)} : {})};
    const d = await ask(p, body);
    if (!d._ok) return;
    if (resetSel) resetSel();
    notify(d.coming ? 'Getting ' + songsOf(d.coming) + ' again' : what === 'doubles' ? 'Deleted ' + filesOf(d.done || 0) : 'Done');
    await refreshLook(p);
  };
  const top = el('div', {class: 'dr-look-top'},
    el('div', {class: 'x'}, (kinds.length ? 'Found in ' : 'Nothing wrong in ') + filesOf(r.seen || p.songs || 0) + (l.at ? ', ' + ago(l.at) : '')),
    el('div', {class: 'btns'}, btn('Check again', rerun, 'ghost', 'refresh'), btn('Close', close, 'ghost')));

  return [top, ...kinds.map(k => {
    const e = r[k], none = e.nowhere || 0, fk = p.key + ':check:' + k;
    const title = k === 'exceptions' ? songsOf(e.n) + ' not on ' + (e.source_name || 'the mirrored drive')
      : k === 'lossy' ? songsOf(e.n) + ' without a lossless file'
      : filesOf(e.n) + {damaged: ' damaged', missing: ' missing', doubles: ' double'}[k];
    const text = k === 'exceptions'
      ? [e.movable ? songsOf(e.movable) + ' can move to ' + e.source_name : null, e.lossy_only ? songsOf(e.lossy_only) + ' lossy (' + e.source_name + ' takes lossless only)' : null, !e.source_here ? e.source_name + ' isn’t connected' : null].filter(Boolean).join(' · ')
      : k === 'doubles' ? 'The better file stays. Frees ' + size(e.bytes || 0)
      : k === 'lossy' ? 'No device has a lossless file of them'
      : none ? (none === e.n ? 'No' : none.toLocaleString() + ' with no') + ' good copy on another device' : '';

    let content;
    if (k === 'exceptions') {
      content = renderExceptionsPanel(e, {drive: p, onDone: () => refreshLook(p)});
    } else {
      content = selectableSongs({
        selKey: fk,
        songs: e.songs,
        total: e.n,
        defaultAll: true,
        allowSearch: k === 'lossy',
        chipOf: s => ({
          text: [s.type, s.size ? size(s.size) : null, k === 'damaged' && !s.elsewhere ? 'Only copy' : null].filter(Boolean).join(' · '),
          tone: k === 'damaged' || k === 'missing' ? 'warn' : '',
        }),
        actionsOf: (sel, resetSel) => {
          const acts = [];
          if (k === 'damaged') {
            const canRep = e.n > none;
            if (canRep) {
              const b = btn('Repair ' + filesOf(sel.length), () => fix('damaged', sel, resetSel), 'primary');
              b.disabled = !sel.length;
              acts.push(b);
            }
            const del = btn('Delete ' + filesOf(sel.length), () => deleteSelected(p, sel, resetSel), 'ghost danger', 'trash');
            del.disabled = !sel.length;
            acts.push(del);
          } else if (k === 'missing') {
            const label = e.n > none ? 'Get ' + songsOf(sel.length) + ' again' : 'Remove ' + filesOf(sel.length) + ' from list';
            const b = btn(label, () => fix('missing', sel, resetSel), 'primary');
            b.disabled = !sel.length;
            acts.push(b);
          } else if (k === 'doubles') {
            const b = btn('Delete ' + filesOf(sel.length), () => fix('doubles', sel, resetSel), 'danger', 'trash');
            b.disabled = !sel.length;
            acts.push(b);
          } else if (k === 'lossy') {
            const srch = btn('Search lossless', () => {
              const s = sel[0];
              if (s && app.searchOnline) app.searchOnline((s.artist ? s.artist + ' ' : '') + s.title);
            }, 'primary', 'search');
            srch.disabled = !sel.length;
            acts.push(srch);
            if (!p.card && otherDrives.length) {
              const target = otherDrives[0];
              const cp = btn('Copy to ' + nameOf(target), () => sendSelected(p, sel, target.key, nameOf(target), false, resetSel), 'ghost', 'copy');
              cp.disabled = !sel.length;
              acts.push(cp);
            }
            if (!p.card) {
              const del = btn('Delete ' + filesOf(sel.length), () => deleteSelected(p, sel, resetSel), 'ghost danger', 'trash');
              del.disabled = !sel.length;
              acts.push(del);
            }
          }
          return acts;
        },
      });
    }

    const det = el('details', {class: 'dr-find', open: findOpen.has(fk)},
      el('summary', {}, el('div', {}, el('b', {}, title), text ? el('div', {class: 'x'}, text) : null)),
      content);
    det.addEventListener('toggle', () => {
      if (!det.isConnected) return;
      if (det.open) findOpen.add(fk); else findOpen.delete(fk);
    });
    return det;
  })];
}

// ── A playlist's songs, to one place ──

const pickRow = (on, title, text, run) => el('button', {type: 'button', class: 'dr-pick' + (on ? ' on' : ''), role: 'radio', 'aria-checked': String(on), onclick: run},
  el('span', {class: 'dr-dot'}), el('span', {class: 'dr-pick-t'}, el('b', {}, title), text ? el('small', {}, text) : null));

/// A quality, what the copies would take in it, and the button that starts.
function copyCard(p, plan, label, go, back) {
  const say = el('div', {class: 'dr-size', role: 'status'}, 'Counting…');
  const start = btn(label, async () => { start.disabled = true; await go(); redrawOf(p); }, 'primary');
  const look = async () => {
    const seq = ++plan.seq;
    start.disabled = true;
    const r = await ask(p, {do: 'once', check: true, what: plan.what, format: plan.format});
    if (seq !== plan.seq) return;
    if (!r._ok) { say.textContent = 'Couldn’t count the songs.'; return; }
    say.classList.toggle('bad', !!r.full);
    say.textContent = !r.songs ? 'All of them are here already.'
      : r.full ? songsOf(r.songs) + ' take about ' + size(r.bytes) + ', and only ' + size(r.free) + ' is free. Choose a smaller quality.'
      : (r.have ? r.songs.toLocaleString() + ' more ' + (r.songs === 1 ? 'song' : 'songs') : songsOf(r.songs)) + ', about ' + size(r.bytes) + (r.free != null ? '. ' + size(r.free) + ' is free.' : '.');
    start.disabled = !!r.full || !r.songs && plan.once;
  };
  const tip = el('div', {class: 'dr-size'}), hint = () => { tip.textContent = p.drive && /^opus/.test(plan.format) ? 'For a car or an older player, pick MP3: it plays nearly everywhere.' : ''; };
  hint(); look();
  return el('div', {class: 'dr-plan'},
    formatCard({value: plan.format, offers: qualities(p), usual: shared('smaller_format'), onPick: f => { plan.format = f; hint(); look(); }}),
    say, tip, el('div', {class: 'btns'}, start, back ? btn('Cancel', back, 'ghost') : null));
}

const qualities = p => ((offers.get(p.key) || {}).data || {}).formats || ((app.S.layout || {}).formats || []).map(f => f.wire);

// ── From a playlist's own menu ──

/// The connected phone, where a playlist can be kept as on a drive.
async function askPhone(b, method = 'keep.playlist') {
  try {
    return {...await rpcCall(method, b, {timeoutMs: 30000}), _ok: true};
  } catch (e) {
    notify(app.live ? app.live.name + ': ' + (e.message || 'it didn’t answer') : 'The phone isn’t connected', {kind: 'problem'});
    return {_ok: false};
  }
}
const phoneHere = () => app.live && rpcCan(app.S, 'keep.playlist') ? {phone: true, key: 'phone', here: true, name: app.live.name} : null;

/// The playlist [p] of the page as the drives know it; null when it is empty.
async function listOf(p) {
  const r = await post('/api/drives', {do: 'lists'});
  if (!r._ok) return null;
  const l = (r.playlists || []).find(x => String(x.id) === String(p.id));
  if (!l) notify('There are no songs in it yet');
  return l;
}

/// Which drives and phones keep the songs of a playlist.
export async function keepPlaylistOn(p) {
  const l = await listOf(p);
  if (!l) return;
  const ph = phoneHere(), phone = ph && await askPhone({});
  const body = el('div', {class: 'stack'});
  const sheet = openSheet({title: 'Keep “' + l.name + '” on', subtitle: 'Songs you add to it later come there too.', width: 'min(440px, 95vw)', body, actions: [btn('Done', () => sheet.close(), 'primary')]});
  const line = (name, rule, text, set) => {
    const all = rule.from === 'all', on = all || (rule.playlists || []).includes(l.uid);
    const input = el('input', {type: 'checkbox', checked: on, disabled: all, 'aria-label': name});
    input.addEventListener('change', async () => {
      input.disabled = true;
      if (!await set(input.checked)) input.checked = !input.checked;
      input.disabled = false;
    });
    return el('label', {class: 'opt', style: all ? '' : 'cursor:pointer'}, el('div', {}, el('div', {class: 't'}, name), el('div', {class: 'x'}, all ? 'Every song is kept there' : text)), el('span', {class: 'switch'}, input, el('span', {})));
  };
  const drives = (app.S.places || []).filter(x => x.key && x.rule).map(d => line(nameOf(d), d.rule, d.here ? d.format_label : d.format_label + ' · Not connected', on =>
    setRule(d, {playlists: [...(d.rule.playlists || []).filter(u => u !== l.uid), ...(on ? [l.uid] : [])]})));
  body.append(...drives, ...(phone && phone._ok ? [line(ph.name, phone.rule, phone.format_label, async on => (await askPhone({uid: l.uid, on}))._ok)] : []));
  if (!ph) body.append(el('div', {class: 'dr-note'}, app.live ? app.live.name + ' needs the newest app to keep playlists from here.' : 'A phone is listed here while it is connected.'));
}

/// Its songs as they are now, to one place.
export async function copyPlaylistTo(p) {
  const l = await listOf(p);
  if (!l) return;
  const ph = phoneHere(), phone = ph && await askPhone({});
  if (phone && phone._ok) offers.set('phone', {data: {formats: phone.formats}});
  const to = [...(app.S.places || []).filter(x => x.key && x.here), ...(phone && phone._ok ? [{...ph, rule: phone.rule}] : [])];
  if (!to.length) return;
  const body = el('div', {class: 'stack'});
  const sheet = openSheet({title: 'Copy “' + l.name + '” to', subtitle: songsOf(l.songs) + ', as they are now. Nothing follows later.', width: 'min(520px, 95vw)', body});
  let at = to[0];
  const draw = () => {
    const plan = {what: 'list:' + l.uid, format: (at.rule || {}).format || 'original', seq: 0, once: true};
    body.replaceChildren(
      el('div', {class: 'dr-picks', role: 'radiogroup', 'aria-label': 'Copy to'}, ...to.map(d => pickRow(d === at, nameOf(d), d.total ? size(d.free) + ' free' : '', () => { at = d; draw(); }))),
      copyCard(at, plan, 'Copy', async () => {
        const r = await ask(at, {do: 'once', what: plan.what, format: plan.format});
        if (r._ok) { sheet.close(); notify('Copying ' + songsOf(r.songs) + ' to ' + nameOf(at)); }
      }));
  };
  draw();
}

// ── Details ──

const changeFolder = s => btn('Change…', async () => {
  const path = await choosePath({title: 'Save new songs in', start: s.receive_dir, memo: 'receive'});
  if (path) await post('/api/choose-receive-dir', {path});
}, 'ghost');

const playlistsOf = p => p.lists || (((offers.get(p.key) || {}).data || {}).playlists || []).filter(l => l.on).map(l => l.name);

function details(p, s) {
  const files = Object.entries(p.types || {}).map(([t, n]) => n.toLocaleString() + ' ' + (t === 'OPUS' ? 'Opus' : t)).join(', ');
  const used = p.total ? p.total - p.free : 0, kept = p.streamed || 0;
  const parts = [['here', 'Music', p.bytes], kept > 5e7 ? ['kept', 'Streamed songs', kept] : null].filter(x => x && x[2] > 0);
  const other = Math.max(0, used - parts.reduce((n, x) => n + x[2], 0));
  if (p.total && other > 1e9) parts.push(['other', 'Other files', other]);
  return [
    p.here && p.total ? el('div', {}, el('div', {class: 'room', role: 'img', 'aria-label': size(p.free) + ' free of ' + size(p.total)},
      ...parts.map(([cls, , n]) => el('i', {class: cls, style: 'width:' + Math.max(.6, 100 * n / p.total) + '%'}))),
      el('div', {class: 'room-k'}, ...parts.map(([cls, name, n]) => el('span', {}, el('i', {class: cls}), name + ' ', el('b', {}, size(n)))),
        el('span', {}, el('i', {}), 'Free ', el('b', {}, size(p.free)), ' of ' + size(p.total)))) : null,
    p.into && !p.card ? row(null, 'New songs are saved in', s.receive_dir, s.headless || remote ? null : btn('Open', () => post('/api/open-folder'), 'ghost'), changeFolder(s)) : null,
    p.folders && p.folders.length ? row(null, p.folders.length === 1 ? 'Folder' : 'Folders', p.folders.join('\n')) : null,
    files ? row(null, 'Files', files) : null,
    playlistsOf(p).length ? row(null, 'Playlists kept here', playlistsOf(p).join(', ')) : null,
    ...(p.key === 'own' && s.stream_cache ? cacheSetting(s.stream_cache) : []),
  ];
}

/// What still works while a drive is away.
function awayText(s, p) {
  const waiting = s.waiting_songs || 0, own = (s.places || []).find(x => x.key === 'own') || {};
  const copied = (own.rule || {}).from === 'same' && (p.locs || []).some(l => own.rule.of === 'loc:' + l);
  return 'Plug it in to play its files. ' + (copied ? 'Until then its songs play from the mirror on ' + ownDiskName() + '.' : 'Its songs stay in the library and come back with it.') +
    (waiting ? ' ' + songsOf(waiting) + ' that came meanwhile ' + (waiting === 1 ? 'waits' : 'wait') + ' here for it.' : '');
}

/// The songs that are to come here, and what they wait for.
function coming(s) {
  const k = (s.layout || {}).look || {}, f = s.fetch || {};
  if (k.counting) return el('div', {class: 'dr-coming', role: 'status'}, 'Counting the music here…');
  if (!k.coming) return null;
  return el('div', {class: 'dr-coming', role: 'status'}, songsOf(k.coming) + ' still to come' + (f.waiting && f.left ? ' · waits: ' + f.waiting : f.left ? ' · coming now' : ' · when a device that has them connects'));
}

// ── Songs that streamed here ──

export const cacheSize = bytes => bytes < 1024 ? bytes + ' B' : size(bytes);

export function clearCacheButton(used) {
  const button = btn('Clear', async () => {
    if (await confirmPrompt({title: 'Clear streamed songs on this computer?', message: 'Removes temporary copies. A song that is playing goes on.', confirm: 'Clear'})) {
      await post('/api/stream-cache/clear');
    }
  }, 'ghost');
  button.disabled = !used;
  return button;
}

function cacheSetting(cache) {
  const choices = [[500 * 2**20, '500 MB'], ...[1, 2, 5, 10].map(n => [n * 2**30, n + ' GB'])];
  if (!choices.some(([n]) => n === cache.limit)) choices.push([cache.limit, cacheSize(cache.limit)]);
  const picker = el('select', {'aria-label': 'Most kept of streamed songs', onchange: async () => {
    const r = await post('/api/stream-cache/limit', {bytes: Number(picker.value)});
    if (!r._ok) picker.value = String(cache.limit);
  }}, ...choices.map(([n, label]) => el('option', {value: n, selected: n === cache.limit}, 'At most ' + label)));
  return [row(null, 'Streamed songs', (cache.used == null ? '' : cache.used ? cacheSize(cache.used) + ' kept, so they play again at once. ' : 'None kept now. ') + 'What played longest ago goes first.', picker, clearCacheButton(cache.used))];
}
''';
