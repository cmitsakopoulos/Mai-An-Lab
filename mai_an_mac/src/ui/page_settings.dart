/// Settings page module (`/js/pages/settings.js`): the phone's pages by the
/// phone's names, one open at a time (5.3). In each, this computer's settings
/// come first, then the connected phone's, under its name.
///
/// The phone's rows come from `settings.manifest`; this computer's own blocks
/// live in `#setMacBlocks` and are moved into the open page.
/// `#settings/<page>`, `#settings/<block>` and `#settings/<key>` open the page
/// it is on and mark it.
const uiPageSettingsJs = r'''
import {renderLibraryFiles, initLibraryFiles} from '/js/library_files.js';
import {renderMcp, initMcp} from '/js/mcp.js';
import {renderPageAccess, initPageAccess} from '/js/page_access.js';
import {renderMusicApps, initMusicApps} from '/js/music_apps.js';
import {renderHousehold} from '/js/household.js';
import {formatCard} from '/js/format_card.js';
import {FORMATS, DEFAULT_FORMAT} from '/js/formats.js';
import {renderHealth} from '/js/health.js';
import {renderBackup} from '/js/backup.js';
import {app} from '/js/state.js';
import {
  $, post, el, hhmm, sw, fill, badge, btn, icon, qrPair, PAIR_BY_PIN, viaOf, awaySince,
  linked, SVCS, notify, hl, go, notice, agoMs, size, copyText,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmPrompt, choosePath, renderManifestForm, openSheet, asSection} from '/js/components.js';
import {applyTheme, setTheme} from '/js/look.js';
import {shared, change, settle, dress, flash, marks, onAcross, acrossSig} from '/js/across.js';
import {openSelect} from '/js/select.js';
import {ACCENTS} from '/js/accents.js';
import {factsNow} from '/js/pages/metadata.js';

const REPO = 'https://github.com/cmitsakopoulos/Mai-An-Lab';

// [id, heading in the rail, icon, title, what it is, the phone has rows here]:
// the phone's Settings pages, in its order and words.
const GROUPS = [
  ['sync', null, 'refresh', 'Devices & Sync', 'All your devices have the same library. Each keeps the files you want on it.', true],
  ['playback', 'Listening', 'eq', 'Audio & DSP', 'How the music sounds.', false],
  ['haptics', null, 'phone', 'Haptic Feedback', 'What the phone does in your hand.', true],
  ['library', 'Library', 'folder', 'Storage', 'Where the music files are.', true],
  ['metadata', null, 'disc', 'Metadata', 'The year, genre, cover and other details of your songs.', true],
  ['online', 'Services', 'globe', 'Soulseek', 'The login, the quality of downloads, and what you share.', true],
  ['jarvis', null, 'bot', 'AI Assistant (Jarvis)', 'The assistant, and other apps that may use your library.', true],
  ['look', 'App', 'hq', 'Appearance', 'Colors, and how the library opens.', true],
  ['mac', null, 'mac', 'This computer', 'Notifications, starting up, and what runs in the background.', false],
  ['permissions', null, 'lock', 'Permissions', 'What the phone lets Mai An do.', true],
  ['advanced', null, 'wrench', 'Advanced', 'Backup, the connection, and repairs.', true],
  ['updates', null, 'up', 'Updates', 'New versions, here and on the phone.', true],
  ['about', null, 'info', 'About', 'Versions and the project.', false],
];
const TITLE = Object.fromEntries(GROUPS.map(g => [g[0], g[3]]));
const PHONE_HAS = new Set(GROUPS.filter(g => g[5]).map(g => g[0]));
// Pages with nothing of this computer's: there only while there is a phone.
const PHONE_ONLY = new Set(['haptics', 'permissions']);
// Older names of pages, still in links.
const ALIAS = {downloads: 'online', discovery: 'metadata', system: 'permissions', health: 'libhealth', remote: 'links', more: 'links'};
// Which page a row of the phone's is on, as in the phone app itself.
const PAGE_OF = {
  companion: 'sync', storage: 'library', appearance: 'look', haptics: 'haptics', accounts: 'online',
  assistant: 'jarvis', metadata: 'metadata', updates: 'updates', permissions: 'permissions',
};
// On another page than the rest of its section, as on the phone.
const ROW_PAGE = {'appearance.show_jarvis': 'jarvis'};
const groupOf = (f, sec) => ROW_PAGE[f.key] || PAGE_OF[sec.id] || (TITLE[f.group] ? f.group : ALIAS[f.group]) || 'advanced';
// Rows sit in cards named for what they hold, the phone's cards in its order.
const FAMILIES = [
  [/^assistant\.(llm_|research_|test_)|^appearance\.show_jarvis$/, 'Jarvis'],
  [/^assistant\.(gemini_|load_models)/, 'Gemini connection'], [/^assistant\.ollama_/, 'Local server (Ollama / LM Studio)'],
  [/^assistant\.personality_/, 'Instructions'],
  [/^companion\.sync/, 'Songs'],
  [/^companion\.stream_/, 'Streaming'],
  [/^companion\./, 'Stay reachable'],
  [/^storage\./, 'Folders'],
  [/^appearance\.(glass_opacity|pill_style|accent_color)$/, 'Glass & color'],
  [/^(general\.(startup|library_sort)|appearance\.show_|landing\.)/, 'Pages'],
  [/^haptics\.(haptic_feedback_enabled|strength)$/, 'Haptic Feedback'], [/^haptics\./, 'Feel per action'],
  [/^soulseek\./, 'Soulseek'],
];
const familyOf = (f, sec) => (FAMILIES.find(([re]) => re.test(f.key)) || [0, sec.title])[1];
const familyAt = t => FAMILIES.findIndex(x => x[1] === t);
// Switches the phone keeps behind one row.
const FOLDS = [
  [/^appearance\.show_/, {key: 'library_views', label: 'Library views', icon: 'list'}],
  [/^landing\./, {key: 'search_landing', label: 'Search before you type', icon: 'search'}],
];
const folded = fields => {
  const out = [];
  for (const f of fields) {
    const fold = (FOLDS.find(([re]) => f.type === 'bool' && f.key !== 'appearance.show_jarvis' && re.test(f.key)) || [])[1];
    const at = fold && out.find(x => x.key === fold.key);
    if (at) at.rows.push(f); else out.push(fold ? {...fold, rows: [f]} : f);
  }
  return out;
};

// The phone's rows that are the household's logins, shown in the Logins card.
const KEEP_KEYS = new Set(['companion.sync', 'companion.sync_quality']);
const LOGIN_KEYS = new Set([
  'soulseek.username', 'soulseek.password',
]);

// ── Logins (5.2 F11): one per service for the household ──
const LOGIN_FORMS = {
  soulseek: {title: 'Soulseek', fields: [
    ['username', 'Username', 'text'],
    ['password', 'Password', 'password'],
  ]},
};
let loginsSig = '', loginEditing = null, loginBusy = false;

function loginLine(st) {
  if (!st || !st.set) return 'Not set';
  const who = st.by ? ' by ' + st.by : '';
  const when = st.at ? ' · ' + agoMs(st.at) : '';
  if (st.locked) return 'Set' + who + when + ' · opens here once this computer meets a phone or computer that has the household key';
  const name = st.username;
  return 'Set' + (name ? ' as ' + name : '') + who + when;
}

function renderLogins(s) {
  const box = $('loginsCard');
  if (!box) return;
  const L = s.logins;
  const sig = JSON.stringify([L, loginEditing, loginBusy, s.providers]);
  if (sig === loginsSig) return;
  // Don't redraw under someone typing a login.
  if (loginEditing && box.contains(document.activeElement)) return;
  loginsSig = sig;
  if (!s.providers || !L) {
    fill(box, el('div', {class: 'small mute'}, !s.providers
      ? 'This computer has no VPN check, so it keeps no logins.'
      : 'Logins show once the library is open.'));
    return;
  }
  fill(box, ...Object.entries(LOGIN_FORMS).map(([src, form], i) => {
    const st = L[src] || {};
    if (loginEditing !== src) {
      return el('div', {class: 'opt'}, el('div', {class: 'thumb acc'}, icon('user')),
        el('div', {}, el('div', {class: 't'}, form.title), el('div', {class: 'x'}, loginLine(st))),
        el('div', {class: 'btns'},
          btn(st.set ? 'Change…' : 'Add…', () => { loginEditing = src; renderLogins(app.S); }, 'ghost'),
          st.set ? btn('Remove…', () => removeLogin(src, form.title), 'ghost danger') : null));
    }
    const inputs = {};
    const rows = form.fields.map(([k, label, type]) => {
      const input = el('input', type === 'checkbox'
        ? {type, id: 'login-' + src + '-' + k}
        : {type, id: 'login-' + src + '-' + k, autocomplete: 'off', spellcheck: 'false', placeholder: label,
            value: k === 'username' && st.username ? st.username : k === 'email_or_userid' && st.account ? st.account : ''});
      inputs[k] = input;
      return type === 'checkbox'
        ? el('label', {class: 'small', style: 'display:flex;gap:8px;align-items:center;cursor:pointer'}, input, label)
        : el('label', {class: 'small', style: 'display:grid;gap:4px'}, label, input);
    });
    const save = async () => {
      const login = {};
      for (const [k, , type] of form.fields) login[k] = type === 'checkbox' ? inputs[k].checked : inputs[k].value;
      loginBusy = true; renderLogins(app.S);
      try {
        const r = await post('/api/logins/set', {source: src, login});
        if (r._ok) {
          app.S.logins = r.logins; loginEditing = null;
          notify(form.title + ' login saved for the household');
        }
      } finally { loginBusy = false; loginsSig = ''; renderLogins(app.S); }
    };
    return el('div', {class: 'opt', style: 'display:grid;gap:10px' + (i ? '' : ';border-top:0')},
      el('div', {class: 't'}, form.title),
      ...rows,
      el('div', {class: 'x'}, 'All your devices use this login after their next sync.'),
      el('div', {class: 'btns'},
        btn(loginBusy ? 'Saving…' : 'Save', save, 'primary', 'check'),
        btn('Cancel', () => { loginEditing = null; loginsSig = ''; renderLogins(app.S); })));
  }));
}

// ── Soulseek sharing, as in the phone's Settings: the folder and its count ──
let sharingSig = '';
const sharedText = n => n ? n.toLocaleString() + (n === 1 ? ' file' : ' files') + ' shared' : 'Nothing to share here yet';

function renderSharing(s) {
  const box = $('sharingCard'), st = s.soulseek_here || {};
  if (!box) return;
  const sig = JSON.stringify([st.available, st.unavailable, st.shareFolder, st.shareFiles, st.shareScanning, st.shareMissing, Math.floor((st.shareScannedAtMs || 0) / 60000)]);
  if (sig === sharingSig) return;
  sharingSig = sig;
  if (!st.available) { fill(box, el('div', {class: 'lf-note'}, st.unavailable || 'Soulseek does not run on this computer.')); return; }
  fill(box,
    el('div', {class: 'opt'}, el('div', {class: 'thumb acc'}, icon('folder')),
      el('div', {}, el('div', {class: 't'}, 'Shared folder'), el('div', {class: 'x'}, st.shareFolder)),
      el('div', {class: 'btns'}, btn('Change…', chooseShare, 'ghost'))),
    el('div', {class: 'opt'}, el('div', {class: 'thumb acc'}, icon('refresh')),
      el('div', {}, el('div', {class: 't'}, st.shareScanning ? 'Reading the folder…' : st.shareMissing ? 'The folder isn’t there now. Is its drive connected?' : st.shareFiles == null ? 'Not read yet' : sharedText(st.shareFiles) + (st.shareScannedAtMs ? ' · read ' + new Date(st.shareScannedAtMs).toLocaleString([], {day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit'}) : '')),
        el('div', {class: 'x'}, 'Other Soulseek users can download what is in this folder, and nothing else. Share only music you are allowed to. Downloads need a shared folder.')),
      el('div', {class: 'btns'}, btn('Rescan', async () => {
        try {
          const r = await rpcCall('soulseek.share_rescan', {}, {timeoutMs: 120000, device: 'this'});
          notify(sharedText((r && r.files) || 0));
        } catch (e) { notify(e.message || 'Could not read the folder', {kind: 'problem'}); }
      }, 'ghost', 'refresh'))));
}

async function chooseShare() {
  const path = await choosePath({title: 'Share on Soulseek', confirm: 'Share this folder', start: app.S.receive_dir, memo: 'share'});
  if (!path) return;
  const r = await post('/api/choose-share-dir', {path});
  if (r._ok) notify(sharedText(r.files) + (r.now ? '' : '. The old folder stays shared until the files moving now are done.'));
}

async function removeLogin(src, title) {
  const ok = await confirmPrompt({
    title: 'Remove the ' + title + ' login?',
    message: 'Every phone and Companion in the household stops using it after their next sync. Downloads from ' + title + ' stop until a login is added again.',
    confirm: 'Remove', danger: true,
  });
  if (!ok) return;
  const r = await post('/api/logins/set', {source: src, login: null});
  if (r._ok) { app.S.logins = r.logins; loginsSig = ''; renderLogins(app.S); notify(title + ' login removed for the household'); }
}

let relayUi = null;
let manifest = null, loading = false, loadError = null, wasLive = false;
let query = '', current = 'sync', showAdvanced = false;
let pendingSub = '', lastSub = null, drawnSig = '', manifestSig = '', manifestAt = 0;
const busyKeys = new Set();
// Gemini models the phone listed for its saved key (Load Gemini models /
// Test connection): the model field becomes a list to pick from.
let geminiModels = null;
let blocks = []; // this computer's, in the page's own order
const sections = {}; // page id → {sec, cards, link}

const terms = () => query.trim().toLowerCase().split(/\s+/).filter(Boolean);
const matches = (hay, ts) => ts.every(t => hay.includes(t));

// Phone fields rendered directly inside the Phone device's fold in Devices.
const DEVICE_PHONE_KEYS = /^companion\.(stream_|reachable_|stay_reachable$)/;
const cleanPhoneLabel = f => ({
  ...f,
  label: String(f.label || '').replace(/^(Library view|Search landing|Soulseek|Stay reachable)(: | (?=[a-z]))/, '').replace(/^./, c => c.toUpperCase()),
});

function phoneDeviceControls(s) {
  const can = rpcCan(s, 'settings.manifest');
  if (!can || !manifest) return null;
  const streaming = [], reachable = [];
  for (const sec of (manifest.sections || [])) {
    for (const f of (sec.fields || [])) {
      if (/^companion\.stream_/.test(f.key)) streaming.push(cleanPhoneLabel(f));
      else if (/^companion\.(reachable_|stay_reachable$)/.test(f.key)) reachable.push(cleanPhoneLabel(f));
    }
  }
  if (!streaming.length && !reachable.length) return null;
  const busy = [...busyKeys].filter(k => DEVICE_PHONE_KEYS.test(k));
  return {
    streaming,
    reachable,
    busyKeys,
    onAction: runPhoneAction,
    onChange: setPhone,
    sig: JSON.stringify([streaming, reachable, busy]),
  };
}

export function renderSettings(s) {
  const can = rpcCan(s, 'settings.manifest');
  if (can && !wasLive) { manifest = null; loadError = null; }
  wasLive = can;
  // Read again now and then, for what was changed on the phone meanwhile.
  const stale = Date.now() - manifestAt > 45000 && !busyKeys.size && !document.hidden;
  if (can && !loading && !loadError && (!manifest || stale)) loadManifest(!!manifest);
  const searching = query.trim().length > 0;
  const on = g => searching || current === g;
  renderMacBlocks(s, on);
  renderShared(s);
  if (on('online')) { renderLogins(s); renderSharing(s); }
  if (on('library')) renderLibraryFiles(s);
  if (on('jarvis')) renderMcp(s);
  if (on('mac')) { renderPageAccess(s); renderMusicApps(s); }
  if (on('sync')) { renderHousehold(s, phoneDeviceControls(s)); renderHealth(s); }
  if (on('advanced')) renderBackup(s);
  if (current === 'metadata' && !query) renderFacts();
  if (app.sub !== lastSub) { lastSub = app.sub; pendingSub = app.sub || ''; }
  draw();
}

async function loadManifest(silent = false) {
  if (loading) return;
  loading = true;
  loadError = null;
  if (!silent) draw();
  try {
    manifest = await rpcCall('settings.manifest', {}, {timeoutMs: 8000});
    manifestSig = JSON.stringify(manifest.sections);
  } catch (e) {
    // The phone left or changed how it connects mid-read: no error, it's
    // read again once it's back. So is a look that was only a refresh.
    if (e.code !== 'offline' && !silent) loadError = e.message || 'Could not load settings from the phone';
  } finally {
    manifestAt = Date.now();
    loading = false;
    if (app.S && (query.trim().length > 0 || current === 'sync')) renderHousehold(app.S, phoneDeviceControls(app.S));
    draw();
  }
}

/// The phone these pages show, or the one that was here last.
function phoneName(s) {
  if (app.live) return app.live.name;
  const known = (s.clients || [])[0] || ((s.household || {}).devices || []).find(d => d.kind === 'phone');
  return (s.away && s.away.device) || (known && known.name) || '';
}

/// The page [sub] is on: a page, a block of this computer's, a row in one,
/// or a row of the phone's. Null: not here (yet).
function pageOf(sub) {
  if (TITLE[sub]) return sub;
  if (TITLE[ALIAS[sub]]) return ALIAS[sub];
  const at = targetOf(sub), block = at && at.closest('[data-block]');
  if (block) return block.dataset.group;
  for (const sec of (manifest && manifest.sections) || []) for (const f of sec.fields || []) {
    if (f.key === sub) { if (f.advanced) showAdvanced = true; return groupOf(f, sec); }
  }
  return null;
}
const targetOf = sub => document.getElementById('set-' + sub) || document.querySelector('[data-block="' + CSS.escape(ALIAS[sub] || sub) + '"]');

// The phone's rows and this computer's blocks of the open page (of every
// page with a match, while searching). Only redrawn when something it shows
// changed, so typing in a field isn't interrupted by the state pushed every
// few seconds.
function draw() {
  if (document.body.dataset.page !== 'settings' || !app.S) return;
  const S = app.S, can = rpcCan(S, 'settings.manifest'), name = phoneName(S);
  if (pendingSub) {
    const g = pageOf(pendingSub);
    // The equalizer is a page of its own.
    if (g === 'playback') { pendingSub = ''; go('audio'); return; }
    if (g) { current = g; if (query) { query = ''; $('setQ').value = ''; } }
  }
  const ts = terms();
  const sig = JSON.stringify([can, name, loading && !manifest, loadError, manifestSig, query, current, showAdvanced,
    !!geminiModels, [...busyKeys], rpcCan(S, 'config.raw_read')]);
  if (sig === drawnSig) { resolvePending(); return; }
  drawnSig = sig;

  // The phone's rows by page, each keeping the phone's order.
  const byGroup = {};
  for (const sec of (manifest && can ? manifest.sections || [] : [])) {
    for (const f0 of sec.fields || []) {
      const f = f0.key === 'assistant.gemini_model' && geminiModels ? {...f0, type: 'enum', options: geminiModels} : f0;
      // The same on all devices: said once, with this computer's.
      if (f.shared || LOGIN_KEYS.has(f.key)) continue;
      // Its card says these.
      if (KEEP_KEYS.has(f.key) && rpcCan(S, 'keep.drive')) continue;
      const g = groupOf(f, sec);
      // Streaming & Stay reachable live inside the Phone device's fold in Devices.
      if (g === 'sync' && !ts.length && DEVICE_PHONE_KEYS.test(f.key)) continue;
      if (ts.length && !matches([f.label, f.help, f.key, sec.title, TITLE[g], ...(f.keywords || [])].join(' ').toLowerCase(), ts)) continue;
      const fam = familyOf(f, sec);
      ((byGroup[g] = byGroup[g] || {})[fam] = byGroup[g][fam] || {title: fam, fields: []}).fields.push(cleanPhoneLabel(f));
    }
  }

  // Only the AI in use shows how it connects, as on the phone.
  const ai = Object.values(byGroup.jarvis || {}).flatMap(c => c.fields).find(f => f.key === 'assistant.llm_provider');
  const otherAi = !ai ? null : ai.value === 'gemini' ? 'Local server (Ollama / LM Studio)' : 'Gemini connection';

  // What every page not shown had goes back first.
  let any = false;
  const home = $('setMacBlocks');
  for (const [g] of GROUPS) {
    const {sec, cards, link} = sections[g];
    const here = !PHONE_ONLY.has(g) || !!name;
    link.hidden = !here;
    const wanted = here && (ts.length > 0 || g === current);
    const mine = [], theirs = [];
    let rows = 0;
    for (const b of blocks.filter(b => b.dataset.group === g)) {
      const ok = wanted && (!b.dataset.needs || rpcCan(S, b.dataset.needs)) &&
        (!ts.length || matches((b.dataset.keywords + ' ' + TITLE[g] + ' ' + b.textContent).toLowerCase(), ts));
      if (!ok) { if (b.parentElement !== home) home.append(b); continue; }
      const h2 = b.querySelector('.head h2');
      if (h2) {
        h2.dataset.t = h2.dataset.t || h2.textContent;
        if (ts.length) h2.replaceChildren(...hl(h2.dataset.t, ts));
        else if (h2.textContent !== h2.dataset.t || h2.childElementCount) h2.textContent = h2.dataset.t;
      }
      (b.dataset.of === 'phone' ? theirs : mine).push(b);
      rows++;
    }
    const cardsOf = (wanted ? Object.values(byGroup[g] || {}) : []).filter(c => ts.length || otherAi === null || c.title !== otherAi);
    // Jarvis itself, then where it shows.
    for (const {fields} of cardsOf) fields.sort((a, b) => (a.key === 'appearance.show_jarvis') - (b.key === 'appearance.show_jarvis'));
    for (const {title, fields} of cardsOf.sort((a, b) => familyAt(b.title) - familyAt(a.title))) {
      const shown = showAdvanced || ts.length ? fields : fields.filter(f => !f.advanced);
      const hidden = fields.length - shown.length;
      rows += fields.length;
      theirs.unshift(renderManifestForm([{
        // One card needs no name: the page has it.
        title: cardsOf.length > 1 && title !== TITLE[g] ? title : null,
        fields: folded(shown),
        footer: hidden ? el('button', {class: 'set-more', onclick: () => { showAdvanced = true; draw(); }}, 'Show ' + hidden + ' more') :
          fields.some(f => f.advanced) && !ts.length ? el('button', {class: 'set-more', onclick: () => { showAdvanced = false; draw(); }}, 'Show fewer') : null,
      }], {
        busyKeys, highlight: ts, rowIds: true,
        onAction: (key, field) => runPhoneAction(key, field),
        onChange: setPhone,
      }));
    }
    const parts = [...mine];
    if (theirs.length && can && manifest) parts.push(el('div', {class: 'set-on'}, icon('phone'), 'On ' + name), ...theirs);
    else {
      for (const b of theirs) if (b.parentElement !== home) home.append(b);
      if (wanted && !ts.length && PHONE_HAS.has(g) && g !== 'sync' && name) parts.push(phoneAway(S, can, name));
    }
    const filtered = parts.filter(Boolean);
    const sameNodes = cards.children.length === filtered.length && filtered.every((n, i) => cards.children[i] === n);
    if (!sameNodes) cards.replaceChildren(...filtered);
    sec.hidden = !wanted || !parts.length;
    link.classList.toggle('on', !ts.length && g === current);
    if (!ts.length && g === current) link.setAttribute('aria-current', 'page'); else link.removeAttribute('aria-current');
    link.classList.toggle('dim', ts.length > 0 && !parts.length);
    link.querySelector('.count').textContent = ts.length && parts.length ? String(rows) : '';
    any = any || !sec.hidden;
  }
  $('setNone').hidden = any;
  resolvePending();
}

/// Where the phone's rows would be, while they aren't.
function phoneAway(s, can, name) {
  const line = (text, b) => el('div', {class: 'set-away', role: 'status'}, icon('phone'), el('span', {}, text), b);
  if (loadError) return line('Couldn’t read the settings of ' + name + ': ' + loadError, btn('Try again', () => loadManifest(), 'ghost'));
  if (can && !manifest) return line('Reading the settings of ' + name + '…');
  if (can) return null;
  return line(app.live ? name + ' needs an update to show its settings here.' : 'The settings of ' + name + ' show here when it is connected.');
}

async function setPhone(key, value, field) {
  if (!manifest) return false;
  busyKeys.add(key);
  try {
    const res = await rpcCall('settings.set', {key, value, baseRev: manifest.rev}, {timeoutMs: 10000});
    manifest.rev = res.rev;
    updateLocalField(key, field.type === 'secret' ? {isSet: !!res.isSet} : {value: res.value});
    // It decides which rows are under it.
    if (key === 'companion.stream_songs') await loadManifest(true);
    notify(field.type === 'secret'
      ? (res.isSet ? field.label + ' updated on the phone' : field.label + ' cleared on the phone')
      : 'Saved on the phone');
    return true;
  } catch (e) {
    if (e.code === 'conflict') {
      notify('Settings changed on the phone, so they were read again', {kind: 'problem'});
      await loadManifest(true);
    } else {
      notify(e.message || 'The phone refused that change', {kind: 'problem'});
    }
    return false;
  } finally {
    busyKeys.delete(key);
    if (app.S && (query.trim().length > 0 || current === 'sync')) renderHousehold(app.S, phoneDeviceControls(app.S));
    draw();
  }
}

/// A manifest action the phone runs (`field.rpc`): Test connection, Load
/// Gemini models.
async function runPhoneAction(key, field) {
  if (!field.rpc || busyKeys.has(key)) return;
  busyKeys.add(key);
  draw();
  try {
    const res = await rpcCall(field.rpc, {}, {timeoutMs: 45000});
    if (res && Array.isArray(res.models) && res.models.length) geminiModels = res.models;
    if (res && res.message) notify(res.message, {kind: res.ok === false ? 'problem' : 'confirm'});
    else if (res && res.models) notify(res.models.length + ' Gemini models available.');
  } catch (e) {
    notify(e.message || 'The phone could not do that', {kind: 'problem'});
  } finally {
    busyKeys.delete(key);
    if (app.S && (query.trim().length > 0 || current === 'sync')) renderHousehold(app.S, phoneDeviceControls(app.S));
    draw();
  }
}

// `#settings/<block>` or `#settings/<key>`: scroll there and flash it, once
// it exists (a phone row appears only after the manifest arrives).
function resolvePending() {
  const sub = pendingSub;
  if (!sub) return;
  if (TITLE[sub] || TITLE[ALIAS[sub]]) { pendingSub = ''; scrollTo({top: 0}); return; }
  const t = targetOf(sub);
  // The phone's rows are still on their way.
  if (!t && (loading || (!manifest && !loadError && app.S && rpcCan(app.S, 'settings.manifest')))) return;
  pendingSub = '';
  if (!t || t.closest('[hidden]')) return;
  // Open every enclosing fold so nested settings (e.g. inside a Phone device) are visible.
  let cur = t;
  while (cur) {
    const det = cur.closest('details');
    if (!det) break;
    det.open = true;
    cur = det.parentElement;
  }
  const inner = t.children.length === 1 && t.querySelector(':scope>details');
  if (inner) inner.open = true;
  const show = () => { if (t.isConnected && document.body.dataset.page === 'settings') t.scrollIntoView({block: 'nearest', behavior: 'smooth'}); };
  setTimeout(() => {
    show();
    t.classList.add('flash');
    setTimeout(() => t.classList.remove('flash'), 1600);
  }, 40);
}

function openPage(g) {
  settle();
  query = ''; $('setQ').value = '';
  current = lastSub = app.sub = g;
  history.replaceState(null, '', '#settings/' + g);
  scrollTo({top: 0});
  if (app.S) renderSettings(app.S);
}

// ── The settings that are the same on every device (5.3) ──
const SORT_BY = [['date', 'Date Added'], ['artist', 'Artist (A–Z)'], ['album', 'Album (A–Z)'], ['track', 'Track (A–Z)']];
const QUALITY = [['', 'Ask every time'], ['mp3', 'High · MP3 / AAC 320kbps'], ['cd', 'CD Quality · 16-bit FLAC'], ['hires', 'Hi-Res · 24-bit FLAC']];
let sharedSig = '';

function renderShared(s) {
  const h = s.shared;
  $('phoneAppSay').textContent = app.live && app.live.app_version ? app.live.name + ' has v' + versionOf(app.live.app_version).slice(1) + '.' : 'This computer can send your phone a new version.';
  $('aboutPhone').hidden = !(app.live && app.live.app_version);
  if (app.live && app.live.app_version) { $('aboutPhoneT').textContent = app.live.name; $('aboutPhoneV').textContent = versionOf(app.live.app_version); }
  if (!h) return;
  const sig = JSON.stringify(h) + acrossSig();
  if (sig === sharedSig) return;
  sharedSig = sig;
  const row = id => $(id).closest('.opt');
  const pick = (id, key, options) => {
    const now = shared(key), at = $(id), word = v => (options.find(o => o[0] === v) || [])[1] || v;
    fill(at, ...options.map(([v, label]) => el('option', {value: v, selected: v === now}, label)));
    at.onchange = e => change(key, e.target.value);
    at._marks = v => marks(key, x => x === v, true);
    dress(row(id), key, {words: word, show: () => openSelect(at)});
  };
  pick('shSort', 'library_sort', SORT_BY);
  pick('shQuality', 'default_quality', QUALITY);
  fill('shFormat', formatCard({label: 'Default format', value: shared('smaller_format'), offers: FORMATS.filter(f => f.kbps).map(f => f.wire),
    marks: is => marks('smaller_format', is), onPick: v => change('smaller_format', v)}));
  dress(row('shFormat'), 'smaller_format', {words: v => (FORMATS.find(f => f.wire === v) || {label: v}).label, show: flash});
  const now = shared('accent'), named = hex => ACCENTS.find(a => a[1] === hex), own = !named(now);
  const colour = el('input', {type: 'color', value: now.toLowerCase(), 'aria-label': 'Another color'});
  colour.addEventListener('change', () => change('accent', colour.value.toUpperCase()));
  fill('shAccent', ...ACCENTS.map(([name, hex]) => el('button', {type: 'button', class: 'acc-dot' + (hex === now ? ' on' : ''), role: 'radio', 'aria-checked': String(hex === now), title: name, 'aria-label': name, style: '--dot:' + hex, onclick: () => change('accent', hex)}, marks('accent', x => x === hex))),
    el('span', {class: 'acc-dot own' + (own ? ' on' : ''), title: 'Another color', style: '--dot:' + now}, colour, marks('accent', x => !named(x))));
  dress(row('shAccent'), 'accent', {words: v => (named(v) || [v])[0], show: flash});
}
onAcross(() => { if (app.S) renderSettings(app.S); });
const versionOf = v => 'Version ' + v.replace('+', ' (') + (v.includes('+') ? ')' : '');

// ── Filling in what songs lack: its switch, and what it does now ──
let facts = null, factsAt = 0;
async function renderFacts(body) {
  if (!body && Date.now() - factsAt < 15000) return;
  factsAt = Date.now();
  const r = await post('/api/facts', body || {}).catch(() => null);
  if (r && r._ok) facts = r;
  if (!facts) return;
  sw('factsOn', facts.on);
  $('factsSay').textContent = factsNow(facts)[1] + '.' + (facts.on && !facts.by ? ' Soulseek results get their covers too.' : '');
}

// ── This Mac's blocks: filled in place on every state push ──
// This Companion's own updates from GitHub (4.3).
let cuSig = '', cuRightSig = '', svcRightSig = '', pairSig = '', remoteRightSig = '';
function renderCompanionUpdate(s) {
  const u = s.companion_update;
  if (!u) return;
  sw('cuAuto', u.auto);
  const rSig = u.available ? 'out:' + u.latest : u.latest ? 'ok' : '';
  if (rSig !== cuRightSig) {
    cuRightSig = rSig;
    fill('cuRight', u.available ? badge(u.latest + ' is out', 'ok') : u.latest ? badge('Up to date') : null);
  }
  const checked = u.checked_at ? 'Last checked ' + agoMs(Date.parse(u.checked_at)) : 'Not checked yet';
  // Rebuilt only when something changed, so "What's new" stays open.
  const sig = JSON.stringify([u, Math.floor(Date.now() / 60000)]);
  if (sig === cuSig) return;
  cuSig = sig;
  const busy = u.phase !== 'idle';
  const pct = Math.round((u.progress || 0) * 100);
  fill('cuBody',
    el('dl', {class: 'kv', style: 'margin:0 0 10px'},
      el('dt', {}, 'This computer'), el('dd', {}, 'v' + u.version),
      el('dt', {}, 'Latest'), el('dd', {}, u.latest ? 'v' + u.latest : '—'),
      el('dt', {}, 'Checked'), el('dd', {}, checked)),
    u.error ? notice('warn', 'alert', u.error) : null,
    u.available && u.why_not ? notice('', 'info', u.why_not) : null,
    u.phase === 'downloading' ? el('div', {}, el('div', {class: 'small mute'}, 'Downloading… ' + pct + '%'),
      el('div', {class: 'bar blue', style: 'margin-top:6px'}, el('i', {style: 'width:' + pct + '%'}))) : null,
    u.phase === 'verifying' ? el('div', {class: 'small mute'}, 'Checking the download…') : null,
    u.phase === 'restarting' ? el('div', {class: 'small mute'}, 'Restarting into ' + u.latest + '… this page reloads by itself.') : null,
    u.available && u.notes && !busy ? el('details', {style: 'margin:8px 0'}, el('summary', {}, 'What’s new in ' + u.latest),
      el('div', {class: 'small', style: 'white-space:pre-wrap;margin-top:6px;max-height:260px;overflow:auto'}, u.notes)) : null,
    el('div', {class: 'btns', style: 'margin-top:8px'},
      u.available && !u.why_not && !busy ? btn('Update & restart', async () => {
        const ok = await confirmPrompt({
          title: 'Update to ' + u.latest + '?',
          message: 'Downloads ' + size(u.size) + ' from GitHub, checks it, then restarts the Companion. The phone reconnects by itself.',
          confirm: 'Update & restart',
          cancel: 'Not now',
        });
        if (ok) post('/api/companion-update/install');
      }, '', 'down') : null,
      u.phase === 'downloading' ? btn('Cancel', () => post('/api/companion-update/cancel'), 'ghost') : null,
      btn(u.checking ? 'Checking…' : 'Check now', e => { e.currentTarget.disabled = true; post('/api/companion-update/check'); }, 'ghost', 'refresh')));
  if (u.checking || busy) $('cuBody').querySelectorAll('button').forEach(b => { if (b.textContent.startsWith('Check')) b.disabled = true; });
}

function renderMacBlocks(s, on = () => true) {
  if (on('mac')) {
    const box = $('svcs'); let onCount = 0;
    SVCS.forEach(([id, title, desc, status]) => {
      const v = !!s.services[id]; if (v) onCount++;
      let tile = box.querySelector('[data-svc="' + id + '"]');
      if (!tile) {
        tile = el('label', {class: 'svc', 'data-svc': id, id: 'set-mac.' + id},
          el('div', {class: 'd'}, el('div', {class: 't'}, title), el('div', {class: 'x'}, desc), el('div', {class: 's'}, el('span', {class: 'dot'}), el('span', {}))),
          el('span', {class: 'switch'}, el('input', {type: 'checkbox', onchange: e => setService(id, e.target)}), el('span', {})));
        box.append(tile);
      }
      const input = tile.querySelector('input');
      if (document.activeElement !== input) input.checked = v;
      const [cls, text] = status(s);
      const st = tile.querySelector('.s');
      if (st.className !== 's ' + cls) st.className = 's ' + cls;
      if (st.lastChild.textContent !== text) st.lastChild.textContent = text;
      tile.classList.toggle('dis', ((id === 'beacon' || id === 'usb') && !s.services.phone));
    });
    const sRight = onCount + '/' + SVCS.length;
    if (sRight !== svcRightSig) { svcRightSig = sRight; fill('svcRight', badge(onCount + ' of ' + SVCS.length + ' on')); }
    // A server: nobody sees notifications there, and "login" means the
    // service that starts with the computer.
    $('notifyRow').hidden = !!s.headless;
    // A container starts with its host's Docker, not on its own.
    $('loginRow').hidden = !!s.container;
    $('loginT').textContent = s.headless || s.role === 'server' ? 'Start with the computer' : 'Open at login';
    $('loginX').textContent = s.headless || s.role === 'server' ? 'Runs as a service, so the phone finds it after a restart.' : 'Start in the background when you log in to this computer.';
    sw('notify', s.notify); sw('login', s.login_item);
  }
  if (on('updates')) renderCompanionUpdate(s);
  if (on('sync')) {
    const pSig = JSON.stringify([!!s.services.phone, s.pin, s.ips, s.port, s.name, s.remote && s.remote.id, s.remote && s.remote.relay]);
    if (pSig !== pairSig) {
      pairSig = pSig;
      const addr = s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network';
      fill('pairCard', !s.services.phone ? el('div', {class: 'notice warn', style: 'margin-bottom:10px'}, 'Phone connection is off, so nothing can pair. Turn it on in This computer.') : null,
        el('div', {class: 'small mute'}, 'On the phone: ' + PAIR_BY_PIN + ', then this PIN:'),
        el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
        el('div', {class: 'small mute', style: 'margin:8px 0 12px'}, 'By hand: ', el('span', {class: 'mono'}, addr)),
        el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), '', 'undo')), qrPair(s));
    }
  }
  if (on('advanced')) {
    renderRemote(s);
    if (!$('dangerCard').childElementCount) fill('dangerCard', el('div', {class: 'opt', style: 'border-top:0;padding-top:0'},
      el('div', {}, el('div', {class: 'x'}, 'Nothing connects here until one device is paired again with the new PIN; your other devices then come back by themselves. To shut one out, use Forget under Devices or on the Hub.')),
      btn('Unpair…', async () => {
        const ok = await confirmPrompt({
          title: 'Unpair every phone and computer?',
          message: 'Pair one device again and the others come back by themselves. If you lost a device, forget it first, or it comes back too.',
          confirm: 'Unpair',
          cancel: 'Cancel',
          danger: true,
        });
        if (ok) post('/api/unpair');
      }, 'danger')));
  }
}

async function openRawConfig() {
  const area = el('textarea', {class: 'cfg-editor', spellcheck: 'false', autocomplete: 'off', 'aria-label': 'config.toml'});
  let original = '';
  const saveBtn = btn('Save configuration', async () => {
    saveBtn.disabled = true;
    try {
      const res = await rpcCall('config.raw_save', {text: area.value}, {timeoutMs: 15000});
      original = area.value;
      if (res.warning) notify(res.warning, {kind: 'problem'});
      else notify('Configuration saved.');
      loadManifest(true);
      sheet.close();
    } catch (e) {
      notify('Save failed: ' + (e.message || e), {kind: 'problem'});
      saveBtn.disabled = false;
    }
  }, 'primary', 'check');
  saveBtn.disabled = true;
  area.addEventListener('input', () => { saveBtn.disabled = area.value === original; });
  area.addEventListener('keydown', e => {
    if (e.key === 'Tab') { e.preventDefault(); area.setRangeText('  ', area.selectionStart, area.selectionEnd, 'end'); area.dispatchEvent(new Event('input')); }
    if (e.key === 's' && (e.metaKey || e.ctrlKey)) { e.preventDefault(); if (!saveBtn.disabled) saveBtn.click(); }
  });
  const sheet = openSheet({
    title: 'config.toml',
    subtitle: 'On ' + (app.live ? app.live.name : 'the phone') + '. Saved exactly as typed; a file that doesn\'t parse leaves the phone on its current settings.',
    width: 'min(760px, 96vw)',
    body: el('div', {class: 'empty'}, el('b', {}, 'Reading config.toml from the phone…')),
    actions: [btn('Cancel', () => sheet.close(), 'ghost'), saveBtn],
  });
  try {
    const res = await rpcCall('config.raw_read', {}, {timeoutMs: 10000});
    original = area.value = res.text || '';
    sheet.setBody(area);
    area.focus();
  } catch (e) {
    sheet.setBody(el('div', {class: 'notice bad'}, e.message || 'Could not read config.toml'));
  }
}

function updateLocalField(key, patch) {
  if (!manifest) return;
  for (const sec of (manifest.sections || [])) {
    for (const f of (sec.fields || [])) {
      if (f.key === key) { Object.assign(f, patch); return; }
    }
  }
}

function renderRemote(s) {
  const live = app.live;
  const r = s.remote, card = $('remoteCard');
  if (!r || !r.available) {
    relayUi = null;
    if (remoteRightSig !== 'na') { remoteRightSig = 'na'; fill('remoteRight'); }
    fill('remoteCard', el('div', {class: 'small mute'}, 'Not available in this build: libmaian_p2p is missing.'));
    return;
  }
  const rrSig = r.connected ? 'ok:' + (r.path || '') : r.phone ? 'p' : 'n';
  if (rrSig !== remoteRightSig) {
    remoteRightSig = rrSig;
    fill('remoteRight', r.connected ? badge('Connected' + (r.path ? ' · ' + r.path : ''), 'ok') : r.phone ? badge('Phone paired') : badge('No phone yet'));
  }
  if (!relayUi || !card.contains(relayUi.root)) {
    const using = el('dd', {class: 'ell'}), home = el('dd', {class: 'mono ell'}), phone = el('dd', {}), check = el('dd', {}), checkT = el('dt', {}, 'Relay check');
    const input = el('input', {type: 'text', placeholder: 'https://relay.example.com', spellcheck: 'false', autocomplete: 'off', 'aria-label': 'Relay address', style: 'flex:1;min-width:220px'});
    const save = btn('Use this relay', () => setRelay(input.value.trim()), 'ghost');
    const back = btn('Back to n0\'s relays', () => setRelay(''), 'ghost');
    input.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); save.click(); } });
    const net = el('dd', {}), router = el('dd', {}), portDd = el('dd', {}), hint = el('div', {class: 'small', style: 'margin-top:8px'});
    const portIn = el('input', {type: 'number', min: '0', max: '65535', 'aria-label': 'Remote port', style: 'width:110px'});
    const portSave = btn('Use this port', () => setUdpPort(portIn.value), 'ghost');
    portIn.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); portSave.click(); } });
    portDd.append(portIn, ' ', portSave);
    const root = el('div', {},
      el('div', {class: 'small mute'}, 'When the phone and this computer can\'t reach each other directly, the link goes through a relay. The link is end-to-end encrypted: the relay\'s operator sees which two devices talk and when, never what they say. n0\'s public relays are the default; run your own iroh-relay to keep even that to yourself.'),
      el('dl', {class: 'kv', style: 'margin:12px 0'}, el('dt', {}, 'Phone'), phone, el('dt', {}, 'Relay'), using, el('dt', {}, 'Connected to'), home, checkT, check, el('dt', {}, 'This network'), net, el('dt', {}, 'Router'), router, el('dt', {}, 'Remote port (UDP)'), portDd),
      hint,
      el('div', {class: 'btns', style: 'flex-wrap:wrap'}, input, save, back),
      el('div', {class: 'small mute', style: 'margin-top:8px'}, 'A phone that is away and not connected can\'t reach this computer until it is home again, or scans a new QR code.'));
    relayUi = {root, using, home, phone, check, checkT, input, save, back, net, router, portIn, portSave, hint};
    card.replaceChildren(root);
  }
  const u = relayUi;
  u.using.textContent = r.relay ? r.relay : 'n0\'s public relays (default)';
  u.using.className = r.relay ? 'mono ell' : 'ell';
  u.home.textContent = r.home_relay ? r.home_relay.replace(/\/$/, '') : r.running ? 'connecting…' : 'not running (no phone paired)';
  u.back.hidden = !r.relay;
  // 5.3 direct first: how the link reached the phone, in one plain line.
  const ms = (r.path || '').split(' · ')[1];
  u.phone.textContent = r.connected && r.dial ? r.dial + (ms ? ' · ' + ms : '') : r.connected ? 'Connected · ' + (r.path || 'connecting') : !r.phone ? 'Sets itself up when the phone first connects at home' : live ? 'Connected at home (' + viaOf(live) + ')' : s.away ? s.away.title + ' · ' + awaySince(s.away).toLowerCase() : 'Not connected';
  const c = r.relay_check;
  u.check.textContent = !c ? '' : (c.ok ? 'The relay answers' : c.error || 'The relay doesn\'t answer') + ' · checked ' + hhmm(c.at);
  u.check.style.color = c && !c.ok ? 'var(--bad)' : '';
  u.check.hidden = u.checkT.hidden = !c;
  // 5.3 R2/R3: what iroh's network check found, and the port to forward.
  const n = r.net;
  const place = relayPlace(r.home_relay), relayMs = n && n.relay_ms && r.home_relay ? n.relay_ms[r.home_relay] : null;
  u.net.textContent = !n ? (r.running ? 'checking…' : '—')
    : r.why_relayed && !r.dial ? r.why_relayed
    : [n.udp_v4 || n.udp_v6 ? (n.udp_v6 ? 'UDP works (IPv4 and IPv6)' : 'UDP works') : 'UDP blocked', n.symmetric ? 'strict NAT' : null, n.global_v4 ? 'seen as ' + n.global_v4 : null, place ? 'relay ' + place + (relayMs != null ? ', ' + Math.round(relayMs) + ' ms' : '') : null].filter(Boolean).join(' · ');
  u.net.style.color = r.why_relayed && !r.dial ? 'var(--bad)' : '';
  // 5.3 direct first: whether the router opened the port by itself.
  const pm = r.portmap;
  const offers = pm ? [pm.upnp && 'UPnP', pm.nat_pmp && 'NAT-PMP', pm.pcp && 'PCP'].filter(Boolean) : [];
  u.router.textContent = !pm ? (r.running ? 'checking…' : '—')
    : pm.mapped ? 'Opened UDP ' + (pm.external || '').split(':').pop() + ' by itself (' + ({upnp: 'UPnP', 'nat-pmp': 'NAT-PMP', pcp: 'PCP'}[pm.protocol] || pm.protocol) + ')'
    : !pm.probed ? 'checking…'
    : offers.length ? 'Offers ' + offers.join(', ') + ' but didn\'t open the port'
    : 'Doesn\'t open ports by itself (no UPnP, NAT-PMP or PCP)';
  if (document.activeElement !== u.portIn) u.portIn.value = String(r.udp_port ?? '');
  const bound = (r.udp_ports || [])[0];
  const lan = (s.ips || [])[0];
  u.hint.textContent = r.port_error ? r.port_error + '. The link uses UDP ' + (bound || 'another port') + ' for now.'
    : r.kept_apart ? 'This Wi-Fi keeps your devices apart. For full speed, use the USB cable or the phone\'s hotspot.'
    : r.udp_port && r.connected && r.path && r.path.startsWith('relayed') && !(pm && pm.mapped)
      ? 'The phone is on a relay. To let it come straight in from outside, forward UDP port ' + r.udp_port + ' on your router to this computer' + (lan ? ' (' + lan + ')' : '') + '. It can\'t help when your internet provider shares one public address among many homes (carrier NAT): then only IPv6 gets in.'
        + (r.outside_seen ? ' It did come straight in on ' + new Date(r.outside_seen).toLocaleDateString(undefined, {day: 'numeric', month: 'short'}) + '.' : '')
      : r.outside_seen ? 'Reachable from outside: the phone came straight in, last on ' + new Date(r.outside_seen).toLocaleString(undefined, {day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit'}) + '.'
      : '';
  u.hint.style.color = r.port_error ? 'var(--bad)' : 'var(--mute)';
  u.hint.hidden = !u.hint.textContent;
}

function relayPlace(url) {
  if (!url) return '';
  const first = String(url).replace(/^https?:\/\//, '').split('.')[0];
  return ({use1: 'US East', usw1: 'US West', euc1: 'Frankfurt', aps1: 'Singapore'})[first.replace(/-\d+$/, '')] || first;
}

async function setUdpPort(text) {
  const p = Number(String(text).trim());
  if (!Number.isInteger(p)) { notify('A port is a number, 1024 to 65535 (0 for any)', {kind: 'problem'}); return; }
  const r = app.S && app.S.remote;
  if (r && r.connected) {
    const ok = await confirmPrompt({
      title: 'Move the remote link to port ' + p + '?',
      message: 'The phone drops for a few seconds and reconnects by itself.',
      confirm: 'Move',
      cancel: 'Cancel',
    });
    if (!ok) return;
  }
  const res = await post('/api/remote/port', {port: p});
  if (res._ok) notify(p === 0 ? 'The remote link uses any free UDP port' : 'The remote link uses UDP port ' + p);
}

async function setRelay(url) {
  const r = app.S && app.S.remote, u = relayUi;
  if (!u) return;
  if (!url && !r.relay) return;
  if (r.phone && !r.connected) {
    const ok = await confirmPrompt({
      title: 'Change relay while phone is away?',
      message: 'The phone isn\'t connected. If it\'s away, it can\'t reach this computer until it is home again, or scans a new QR code.',
      confirm: 'Change relay',
      cancel: 'Cancel',
    });
    if (!ok) return;
  }
  const label = u.save.lastChild.textContent;
  u.save.disabled = u.back.disabled = true;
  if (url) u.save.lastChild.textContent = 'Checking the relay…';
  const res = await post('/api/remote/relay', {url});
  u.save.disabled = u.back.disabled = false; u.save.lastChild.textContent = label;
  if (res._ok) { u.input.value = ''; notify(url ? 'Now using the relay at ' + url : 'Back on n0\'s public relays'); }
}

async function setService(id, input) {
  const on = input.checked;
  if (id === 'phone' && !on) {
    const ok = await confirmPrompt({
      title: 'Turn off phone connection?',
      message: 'The phone disconnects until you turn it back on.',
      confirm: 'Turn off',
      cancel: 'Cancel',
      danger: true,
    });
    if (!ok) { input.checked = true; return; }
  }
  await post('/api/service', {name: id, on});
  input.blur();
}

export function initSettings() {
  applyTheme();
  $('themeSeg').addEventListener('click', e => {
    const t = e.target.closest('[data-t]');
    if (t) setTheme(t.dataset.t);
  });
  blocks = [...document.querySelectorAll('[data-block]')];
  blocks.forEach(asSection);
  // The rail and one section per page, built once.
  for (const [g, over, ic, title, desc] of GROUPS) {
    const cards = el('div', {class: 'set-cards'});
    const sec = el('section', {class: 'sec set-group', id: 'sec-' + g, hidden: true},
      el('div', {class: 'sec-head'}, el('h2', {title: desc}, title)), cards);
    const link = el('a', {href: '#settings/' + g, onclick: e => { e.preventDefault(); g === 'playback' ? go('audio') : openPage(g); }},
      el('span', {class: 'rail-ic r-' + g}, icon(ic)), el('span', {}, title), el('span', {class: 'count num'}));
    sections[g] = {sec, cards, link};
    $('setGroups').append(sec);
    if (over) $('setRail').append(el('div', {class: 'rail-h'}, over));
    $('setRail').append(link);
  }
  $('factsOn').addEventListener('change', e => renderFacts({on: e.target.checked}));
  $('setOpenMeta').addEventListener('click', () => go('tools/metadata'));
  $('setOpenDiag').addEventListener('click', () => go('tools/diagnostics'));
  $('setOpenUpdates').addEventListener('click', () => go('tools/updates'));
  $('aboutRepo').addEventListener('click', () => copyText(REPO, 'Link copied'));
  $('notify').addEventListener('change', e => post('/api/notify', {on: e.target.checked}));
  $('cuAuto').addEventListener('change', e => post('/api/companion-update/auto', {on: e.target.checked}));
  $('login').addEventListener('change', e => post('/api/login-item', {on: e.target.checked}));
  $('setOpenSound').addEventListener('click', () => go('audio'));
  $('setOpenCare').addEventListener('click', () => go('hub/care'));
  $('setRawCfg').addEventListener('click', openRawConfig);
  initLibraryFiles();
  initMcp();
  initPageAccess();
  initMusicApps();
  let t = 0;
  $('setQ').addEventListener('input', e => { clearTimeout(t); t = setTimeout(() => { query = e.target.value; draw(); }, 120); });
}
''';
