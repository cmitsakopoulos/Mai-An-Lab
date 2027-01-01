/// Who uses what (`/js/across.js`, 5.3), as on the phone: beside a setting's
/// title the icons of the devices that share it, at its top right corner
/// those that have something else, and for a change the two buttons that say
/// whom it is for. All of it from `s.shared` and `s.across`.
const uiAcrossJs = r'''
import {el, icon, btn, post, openMenu, closeMenu} from '/js/core.js';
import {app} from '/js/state.js';
import {applyAccent, ACCENT} from '/js/look.js';
import {DEVICE_ICONS} from '/js/device_icons.js';
import {DEFAULT_FORMAT} from '/js/formats.js';

// What a device has where nobody chose.
const INITIAL = {accent: ACCENT, library_sort: 'date', default_quality: '', smaller_format: DEFAULT_FORMAT};
const NAMES = {accent: 'accent color', library_sort: 'library sort', default_quality: 'default quality', smaller_format: 'default format'};
// The pictures, by the icon's name in the household.
const PICTURES = {computer: 'desktop', laptop: 'mac', music: 'note'};
export const pictureOf = name => PICTURES[name] || name;

const all = () => app.S?.across || {me: '', devices: [], household: {}};
const me = () => all().devices.find(d => d.uid === all().me);
const agreed = key => all().household[key] ?? INITIAL[key];
const valueOf = (d, key) => d.own[key] ?? agreed(key);
const isOwn = key => key in INITIAL && me()?.own[key] != null;
const together = key => isOwn(key) ? [me()] : all().devices.filter(d => valueOf(d, key) === agreed(key));
const apart = (key, value) => all().devices.filter(d => d.uid !== all().me && valueOf(d, key) != null && valueOf(d, key) !== value);

/// The picture of the device [uid]: the one picked for it, else [usual].
export const deviceIcon = (uid, usual) => { const d = all().devices.find(d => d.uid === uid); return d ? pictureOf(d.icon) : usual; };
/// Redraw when this changes.
export const acrossSig = () => JSON.stringify([app.S?.across, [...pending]]);

// ── A change, and whom it is for ──

// Changed in Settings, and not yet said for whom: [now, what it was].
const pending = new Map();
let redraw = () => {};
/// [fn] draws the settings again.
export const onAcross = fn => { redraw = fn; };

/// What [key] is on this computer, a change still waiting included.
export const shared = key => pending.get(key)?.[0] ?? app.S?.shared?.[key] ?? INITIAL[key];

/// Called with every state.
export function applyShared(s) { if (s.shared) applyAccent(pending.get('accent')?.[0] ?? s.shared.accent); }

/// Saves [value] for the 'household' or this 'device'; without [to], where
/// it was kept before. Null goes back to the household's. False when it was
/// refused.
export async function share(key, value, to, opts) {
  const r = await post('/api/settings/share', {key, value, to}, opts);
  if (!r._ok) return false;
  if (app.S) { app.S.shared = r.shared; app.S.across = r.across; }
  applyShared(r);
  return true;
}

/// [key] was changed in Settings: it shows at once, and is saved when one of
/// the two buttons says for whom. Nothing is asked where no other device has
/// it.
export async function change(key, value) {
  if (!all().devices.some(d => d.uid !== all().me)) { const ok = await share(key, value); redraw(); return ok; }
  const was = pending.get(key)?.[1] ?? shared(key);
  if (value === was) pending.delete(key); else pending.set(key, [value, was]);
  applyShared(app.S);
  drawBar(); redraw();
}

async function save(to, opts) {
  const todo = [...pending];
  pending.clear();
  drawBar();
  for (const [key, [now]] of todo) await share(key, now, to, opts);
  applyShared(app.S);
  redraw();
}

/// Left without a word: each goes where it was kept before.
export const settle = opts => { if (pending.size) save(undefined, opts); };

let bar = null;
function drawBar() {
  const keys = [...pending.keys()], open = keys.length > 0;
  if (!bar) { if (!open) return; bar = el('div', {class: 'save-for', role: 'region', 'aria-label': 'Save for'}); document.body.append(bar); void bar.offsetWidth; }
  if (open) bar.replaceChildren(el('span', {role: 'status'}, 'Save ' + (keys.length > 1 ? keys.length + ' changes' : NAMES[keys[0]]) + ' for'),
    btn('This device', () => save('device'), 'ghost', pictureOf(me()?.icon || 'computer')), btn('Household', () => save('household'), 'primary', 'home'));
  bar.classList.toggle('open', open);
  bar.inert = !open;
}

// ── The icons ──

const pics = (devices, cls) => devices.length ? el('span', {class: cls}, ...devices.slice(0, 4).map(d => el('span', {class: 'dd', title: d.name}, icon(pictureOf(d.icon))))) : null;
const names = devices => devices.map(d => d.uid === all().me ? 'this device' : d.name).join(', ');

/// The devices that have something else, where [is] says it is this. Seen
/// while their row is `ac-show`, or always with [lit].
export const marks = (key, is, lit) => pics(apart(key, shared(key)).filter(d => is(valueOf(d, key))), 'dds' + (lit ? ' lit' : ' mk'));
/// The same for one of a device's own settings, which is [value] here.
export const marksOf = (key, value, is) => pics(apart(key, value).filter(d => is(valueOf(d, key))), 'dds mk');

/// Puts the icons on [row], a setting's. [words] says a value, [show] shows
/// where the others stand; without it they are listed.
export function dress(row, key, {value = shared(key), words = String, show} = {}) {
  const t = row.querySelector('.t');
  row.querySelectorAll(':scope>.ac-c,.t>.ac-t').forEach(x => x.remove());
  const title = t.textContent, list = e => { e.preventDefault(); e.stopPropagation(); who(e.currentTarget, key, title, value, words); };
  if (key in INITIAL && all().devices.length > 1) {
    const own = isOwn(key), same = together(key);
    t.append(el('button', {type: 'button', class: 'ac-t' + (own ? ' own' : ''), 'aria-label': own ? 'Saved for this device' : 'The same on ' + names(same), title: own ? 'Saved for this device' : 'The same on ' + names(same), onclick: list},
      ...same.slice(0, 4).map(d => icon(pictureOf(d.icon)))));
  }
  const others = apart(key, value);
  if (others.length) row.append(el('button', {type: 'button', class: 'ac-c', 'aria-label': names(others) + ': something else. Show it', title: others.map(d => d.name + ': ' + words(valueOf(d, key))).join('\n'),
    onclick: show ? e => { e.preventDefault(); e.stopPropagation(); show(row); } : list}, pics(others, 'dds')));
  return row;
}

/// Shows the marks in [row] for a moment.
export function flash(row) {
  clearTimeout(row._ac);
  row.classList.add('ac-show');
  row._ac = setTimeout(() => row.classList.remove('ac-show'), 4000);
}

/// Every device and what it has; one of them opens its icons.
function who(anchor, key, title, value, words) {
  const own = isOwn(key);
  openMenu(anchor, [{head: !(key in INITIAL) ? 'Each device has its own' : own ? 'Saved for this device' : 'Saved for the household', label: title},
    ...all().devices.filter(d => valueOf(d, key) != null).map(d => ({label: d.uid === all().me ? 'This device' : d.name, sub: words(d.uid === all().me ? value : valueOf(d, key)), icon: pictureOf(d.icon),
      title: 'Change its icon', run: () => pickIcon(anchor, d.uid)})),
    ...(own ? ['-', {label: 'Use the household’s', icon: 'undo', run: async () => { pending.delete(key); drawBar(); await share(key, null, 'household'); applyShared(app.S); redraw(); }}] : [])]);
}

/// The icons the device [uid] can have; the one picked is its icon on every
/// device.
export function pickIcon(anchor, uid) {
  const d = all().devices.find(d => d.uid === uid);
  if (!d) return;
  openMenu(anchor.isConnected ? anchor : document.body, [{head: 'Shown on all your devices', label: 'Icon for ' + (uid === all().me ? 'this device' : d.name)},
    {el: el('div', {class: 'icon-grid', role: 'group', 'aria-label': 'Icons'}, ...DEVICE_ICONS.map(([name, label]) => el('button', {type: 'button', class: name === d.icon ? 'on' : '', 'aria-pressed': String(name === d.icon), onclick: async () => {
      closeMenu(true);
      const r = await post('/api/devices/icon', {uid, icon: name});
      if (r._ok && app.S) { app.S.across = r.across; redraw(); }
    }}, icon(pictureOf(name)), el('small', {}, label))))}], anchor.isConnected ? undefined : {x: innerWidth / 2 - 150, y: innerHeight / 3});
}

addEventListener('pagehide', () => settle({keepalive: true}));
''';
