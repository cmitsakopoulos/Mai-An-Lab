/// Settings page module (`/js/pages/settings.js`): one page for both devices,
/// grouped by what a setting is for (Companion 3.3, step 1b).
///
/// The phone's rows come from `settings.manifest` (each field carries
/// `group`, `keywords`, `default` and `advanced`; older phones are grouped by
/// section). This Mac's own blocks live in `#setMacBlocks` and are moved into
/// their group. `#settings/<group>` and `#settings/<key>` land on a group or
/// a single row, highlighted.
const uiPageSettingsJs = r'''
import {renderLibraryFiles, initLibraryFiles} from '/js/library_files.js';
import {renderMcp, initMcp} from '/js/mcp.js';
import {renderPageAccess, initPageAccess} from '/js/page_access.js';
import {renderHousehold} from '/js/household.js';
import {renderBackup} from '/js/backup.js';
import {forgetArtists} from '/js/covers.js';
import {app} from '/js/state.js';
import {
  $, post, el, hhmm, sw, fill, badge, btn, qrPair, viaOf, awaySince,
  linked, SVCS, notify, stateBox, hl, go, notice, agoMs, size,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmPrompt, renderManifestForm, openSheet} from '/js/components.js';

// Rail order. The phone sends group ids; the titles live here.
const GROUPS = [
  ['playback', 'Playback & Sound', 'How the phone plays music.'],
  ['library', 'Library & Files', 'Where the music lives and how the library opens.'],
  ['online', 'Online', 'Soulseek, download quality, what Search shows first, and artist details.'],
  ['jarvis', 'Jarvis', 'The assistant: provider, model and personality.'],
  ['look', 'Look & feel', 'The phone app\'s glass, accent and category colours.'],
  ['sync', 'Sync & Remote', 'Pairing, transfers, and reaching this computer away from home.'],
  ['mac', 'This computer', 'Notifications, login, and what runs in the background.'],
  ['system', 'Phone system', 'System permissions and supported haptics.'],
  ['advanced', 'Advanced', 'The phone\'s database, caches and config.toml.'],
];
const TITLE = Object.fromEntries(GROUPS.map(([id, t]) => [id, t]));
// The phone still sends its own group ids; two thin ones share one card
// here (5.3 fixes W4).
const GROUP_ALIAS = {downloads: 'online', discovery: 'online'};
// Phones before 3.3 send no `group`: place their rows by section.
const SECTION_GROUP = {
  companion: 'sync', storage: 'online', appearance: 'look', haptics: 'system',
  accounts: 'online', assistant: 'jarvis', metadata: 'online', permissions: 'system',
};
// Within a group, rows sit in cards named for what they hold.
const FAMILIES = [
  [/^companion\./, 'Transfers and reachability'],
  [/^(general\.default_quality|storage\.downloads_folder)$/, 'Downloads'],
  [/^(storage\.library_folder|general\.startup_page|general\.library_sort)$/, 'Library'],
  [/^appearance\.show_(playlists|genres|artists|albums|tracks)$/, 'Library tabs'],
  [/^appearance\.(glass_opacity|pill_style|accent_color)$/, 'Colours and glass'],
  [/^soulseek\./, 'Soulseek'],
  [/^landing\./, 'Search landing'], [/^general\.auto_enrich/, 'Metadata'],
  [/^assistant\.(gemini_|load_models)/, 'Gemini'], [/^assistant\.ollama_/, 'Ollama'],
  [/^(appearance\.show_jarvis|assistant\.)/, 'Assistant'],
  [/^haptics\./, 'Haptics'], [/^permissions\./, 'Permissions'],
];
const familyOf = (f, sec) => (FAMILIES.find(([re]) => re.test(f.key)) || [0, sec.title])[1];
// Where a setting acts: 'phone', 'mac', or 'both' for how the two work
// together (pairing, reaching the Mac, transfers). Phone, Mac and Both
// filter as sets: Phone and Mac each include what's shared; Both is only
// what's shared.
const DEV_SAYS = {phone: 'Phone', mac: 'Computer', both: 'Phone & computer'};
const showsDev = d => !device || d === 'both' || d === device;
const deviceOf = (f, sec) => f.device || (groupOf(f, sec) === 'sync' ? 'both' : 'phone');
const groupOf = (f, sec) => {
  const g = f.group || (f.key === 'storage.library_folder' ? 'library' : SECTION_GROUP[sec.id]) || 'advanced';
  return GROUP_ALIAS[g] || g;
};

// The phone's rows that are the household's logins, shown in the Logins card.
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
    fill('loginsRight', null);
    fill(box, el('div', {class: 'small mute'}, s.role === 'server'
      ? 'The server keeps no logins and downloads nothing: set them on a phone or a Companion.'
      : 'Logins show once the library is open.'));
    return;
  }
  const n = Object.keys(LOGIN_FORMS).filter(k => L[k] && L[k].set).length;
  fill('loginsRight', badge(n ? 'Set' : 'Not set', n ? 'ok' : ''));
  fill(box, ...Object.entries(LOGIN_FORMS).map(([src, form], i) => {
    const st = L[src] || {};
    if (loginEditing !== src) {
      return el('div', {class: 'opt', style: i ? '' : 'border-top:0'},
        el('div', {}, el('div', {class: 't'}, form.title), el('div', {class: 'x'}, loginLine(st))),
        el('div', {class: 'btns'},
          btn(st.set ? 'Change…' : 'Add…', () => { loginEditing = src; renderLogins(app.S); }, '', st.set ? null : 'plus'),
          st.set ? btn('Remove…', () => removeLogin(src, form.title), 'danger', 'trash') : null));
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
      el('div', {class: 'x'}, 'Every phone and Companion in the household uses this login after their next sync.'),
      el('div', {class: 'btns'},
        btn(loginBusy ? 'Saving…' : 'Save', save, 'primary', 'check'),
        btn('Cancel', () => { loginEditing = null; loginsSig = ''; renderLogins(app.S); })));
  }));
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
let query = '', device = '', showAdvanced = false, systemOpen = false;
let pendingSub = '', lastSub = null, drawnSig = '';
const busyKeys = new Set();
// Gemini models the phone listed for its saved key (Load Gemini models /
// Test connection): the model field becomes a list to pick from.
let geminiModels = null;
const sections = {}; // group id → {sec, cards, link}

const terms = () => query.trim().toLowerCase().split(/\s+/).filter(Boolean);
const matches = (hay, ts) => ts.every(t => hay.includes(t));

export function renderSettings(s) {
  const can = rpcCan(s, 'settings.manifest');
  if (can && !wasLive) { manifest = null; loadError = null; }
  wasLive = can;
  if (can && !manifest && !loading && !loadError) loadManifest();
  renderMacBlocks(s);
  renderLogins(s);
  renderLibraryFiles(s); // folders and drives (To review is in Library)
  renderMcp(s);
  renderPageAccess(s);
  renderHousehold(s);
  renderBackup(s);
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
  } catch (e) {
    // The phone left or changed how it connects mid-read: no error, it's
    // read again once it's back.
    if (e.code !== 'offline') loadError = e.message || 'Could not load settings from the phone';
  } finally {
    loading = false;
    draw(true);
  }
}

// The phone's rows and this Mac's blocks, sorted into groups, filtered.
// Only redrawn when something it shows changed, so typing in a field isn't
// interrupted by the state the Mac pushes every few seconds.
function draw(force = false) {
  if (document.body.dataset.page !== 'settings') return;
  const S = app.S;
  const can = !!S && rpcCan(S, 'settings.manifest');
  const ts = terms();
  // A deep link opens what it points into, and it stays open.
  if (pendingSub === 'system') systemOpen = true;
  if (pendingSub && manifest) for (const sec of manifest.sections || []) for (const f of sec.fields || []) {
    if (f.key !== pendingSub) continue;
    if (f.advanced) showAdvanced = true;
    if (groupOf(f, sec) === 'system') systemOpen = true;
  }
  const sig = JSON.stringify([can, loading, loadError, manifest && manifest.rev, query, device, showAdvanced, systemOpen, pendingSub,
    !!geminiModels, [...busyKeys], S && rpcCan(S, 'config.raw_read')]);
  if (!force && sig === drawnSig) { resolvePending(); return; }
  drawnSig = sig;

  // The state line above the groups: loading, offline, error.
  const name = app.live ? app.live.name : 'the phone';
  // Whose settings these are; the revision is for debugging only.
  $('setMeta').textContent = manifest && can ? 'Read from ' + name : '';
  $('setMeta').title = manifest && can ? 'Settings revision ' + manifest.rev : '';
  $('setRefresh').hidden = !can;
  // With no phone, the notice only shows under the Phone filter: that's
  // where its settings would be. An older phone's is always said.
  fill('setState',
    !can ? (app.live
      ? stateBox('offline', 'The phone\'s settings show when it\'s connected', app.live.name + ' needs an update to share its settings over the live link.')
      : device === 'phone'
        ? stateBox('offline', 'The phone\'s settings show when it\'s connected', 'Connect the phone. This computer\'s own settings are below.')
        : null) :
    loadError ? stateBox('error', 'Could not load the phone\'s settings', loadError, btn('Try again', () => loadManifest(), 'primary', 'refresh')) :
    !manifest ? stateBox('loading', 'Reading the phone\'s settings…', 'Fetching them over the live link.') : null);

  // Phone fields by group, each group keeping the phone's section order.
  const byGroup = {};
  for (const sec of (manifest && can ? manifest.sections || [] : [])) {
    for (const f0 of sec.fields || []) {
      const f = f0.key === 'assistant.gemini_model' && geminiModels ? {...f0, type: 'enum', options: geminiModels} : f0;
      const g = groupOf(f, sec);
      if (!showsDev(deviceOf(f, sec))) continue;
      // The household's logins live in the Logins card (5.2 F11).
      if (LOGIN_KEYS.has(f.key)) continue;
      if (ts.length && !matches([f.label, f.help, f.key, sec.title, TITLE[g], ...(f.keywords || [])].join(' ').toLowerCase(), ts)) continue;
      const fam = familyOf(f, sec);
      ((byGroup[g] = byGroup[g] || {})[fam] = byGroup[g][fam] || {title: fam, dev: deviceOf(f, sec), fields: []}).fields.push(f);
    }
  }

  let any = false;
  for (const [g] of GROUPS) {
    const {sec, cards, link} = sections[g];
    const parts = [];
    let rows = 0;
    // Phone cards, one per phone section, advanced rows folded.
    for (const {title: famTitle, dev, fields} of Object.values(byGroup[g] || {})) {
      const shown = showAdvanced || ts.length ? fields : fields.filter(f => !f.advanced);
      const hidden = fields.length - shown.length;
      const adv = fields.some(f => f.advanced);
      rows += fields.length;
      parts.push({order: 50, node: renderManifestForm([{
        title: famTitle,
        right: badge(DEV_SAYS[dev], 'dev'),
        fields: shown,
        footer: hidden ? el('button', {class: 'set-more', onclick: () => { showAdvanced = true; draw(); }}, 'Show ' + hidden + ' advanced') :
          adv && showAdvanced && !ts.length ? el('button', {class: 'set-more', onclick: () => { showAdvanced = false; draw(); }}, 'Hide advanced') : null,
      }], {
        busyKeys, highlight: ts, rowIds: true,
        onAction: (key, field) => runPhoneAction(key, field),
        onChange: setPhone,
      })});
    }
    // This Mac's blocks for the group.
    for (const b of document.querySelectorAll('[data-block][data-group="' + g + '"]')) {
      const ok = (!b.dataset.needs || (S && rpcCan(S, b.dataset.needs))) &&
        showsDev(b.dataset.device) &&
        (!ts.length || matches((b.dataset.keywords + ' ' + TITLE[g] + ' ' + b.textContent).toLowerCase(), ts));
      if (!ok) { $('setMacBlocks').append(b); continue; }
      const h2 = b.querySelector('.head h2');
      if (h2) { h2.dataset.t = h2.dataset.t || h2.textContent; h2.replaceChildren(...hl(h2.dataset.t, ts)); }
      if (!b.querySelector('.head .dev')) {
        const head = b.querySelector('.head');
        let right = head.querySelector('.right');
        if (!right) head.append(right = el('div', {class: 'right'}));
        right.prepend(badge(DEV_SAYS[b.dataset.device] || 'Phone', 'dev'));
      }
      parts.push({order: {logins: 5, locations: 10, sound: 10, pair: 10, general: 10, services: 20, remote: 60, unpair: 90, rawcfg: 90}[b.dataset.block] || 70, node: b});
      rows++;
    }
    parts.sort((a, b) => a.order - b.order);
    // Phone system starts folded: Android-only, rarely needed from a Mac.
    const folded = g === 'system' && !systemOpen && !ts.length;
    if (folded && parts.length) {
      for (const p of parts) if (p.node.dataset && p.node.dataset.block) $('setMacBlocks').append(p.node);
      cards.replaceChildren(el('button', {class: 'ghost set-unfold', onclick: () => { systemOpen = true; draw(); }}, 'Show ' + rows + ' phone setting' + (rows === 1 ? '' : 's')));
    } else {
      cards.replaceChildren(...parts.map(p => p.node));
    }
    sec.hidden = !parts.length;
    link.classList.toggle('dim', !parts.length);
    link.querySelector('.count').textContent = (ts.length || device) && parts.length ? String(rows) : '';
    any = any || parts.length > 0;
  }
  $('setNone').hidden = any || (!manifest && can);
  // Section heads stick just under the toolbar, whatever its height.
  const bar = $('setBar');
  $('setGroups').style.setProperty('--set-top', bar.offsetHeight + (parseFloat(getComputedStyle(bar).top) || 0) + 'px');
  spy();
  resolvePending();
}

async function setPhone(key, value, field) {
  if (!manifest) return false;
  busyKeys.add(key);
  try {
    const res = await rpcCall('settings.set', {key, value, baseRev: manifest.rev}, {timeoutMs: 10000});
    manifest.rev = res.rev;
    updateLocalField(key, field.type === 'secret' ? {isSet: !!res.isSet} : {value: res.value});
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
    draw();
  }
}

// `#settings/<group>` or `#settings/<key>`: scroll there and flash it, once
// it exists (a phone row appears only after the manifest arrives).
function resolvePending() {
  const sub = pendingSub;
  if (!sub) return;
  // The phone's rows are still on their way: they grow the groups above
  // any target, so a scroll now would land on the wrong group.
  if (loading || (!manifest && !loadError && app.S && rpcCan(app.S, 'settings.manifest'))) return;
  const t = document.getElementById('sec-' + sub) || document.getElementById('set-' + sub) || document.querySelector('[data-block="' + CSS.escape(sub) + '"]');
  if (!t) {
    // A phone key still on its way: wait, unless there's no phone to ask.
    if (sub.includes('.') && (query || device)) { query = ''; device = ''; syncBar(); pendingSub = sub; draw(true); return; }
    pendingSub = '';
    return;
  }
  pendingSub = '';
  if (t.closest('[hidden]')) return;
  setTimeout(() => {
    t.scrollIntoView({behavior: 'smooth', block: t.classList.contains('set-group') ? 'start' : 'center'});
    t.classList.add('flash');
    setTimeout(() => t.classList.remove('flash'), 1600);
  }, 40);
}

// Scroll-spy: the rail marks the group under the toolbar.
function spy() {
  if (document.body.dataset.page !== 'settings') return;
  const bar = $('setBar').getBoundingClientRect().bottom;
  let cur = null;
  for (const [g] of GROUPS) {
    const sec = sections[g].sec;
    if (sec.hidden) continue;
    if (!cur || sec.getBoundingClientRect().top <= bar + 24) cur = g;
  }
  if (window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 4) {
    const last = GROUPS.map(([g]) => g).filter(g => !sections[g].sec.hidden).pop();
    if (last) cur = last;
  }
  for (const [g] of GROUPS) sections[g].link.classList.toggle('on', g === cur);
}

function syncBar() {
  $('setQ').value = query;
  for (const b of $('setDev').children) { b.classList.toggle('on', b.dataset.d === device); b.setAttribute('aria-pressed', String(b.dataset.d === device)); }
}

// ── This Mac's blocks: filled in place on every state push ──
// This Companion's own updates from GitHub (4.3).
let cuSig = '';
function renderCompanionUpdate(s) {
  const u = s.companion_update;
  if (!u) return;
  sw('cuAuto', u.auto);
  fill('cuRight', u.available ? badge(u.latest + ' is out', 'ok') : u.latest ? badge('Up to date') : null);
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

function renderMacBlocks(s) {
  const live = app.live;
  const box = $('svcs'); let on = 0;
  SVCS.forEach(([id, title, desc, status]) => {
    const v = !!s.services[id]; if (v) on++;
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
    const st = tile.querySelector('.s'); st.className = 's ' + cls; st.lastChild.textContent = text;
    tile.classList.toggle('dis', ((id === 'beacon' || id === 'usb') && !s.services.phone) || (id === 'offload' && s.services.low_power));
  });
  fill('svcRight', badge(on + ' of ' + SVCS.length + ' on'));
  // A server: nobody sees notifications there, and "login" means the
  // service that starts with the computer.
  $('notifyRow').hidden = !!s.headless;
  // A container starts with its host's Docker, not on its own.
  $('loginRow').hidden = !!s.container;
  $('loginT').textContent = s.headless ? 'Start with the computer' : 'Open at login';
  $('loginX').textContent = s.headless ? 'Runs as a service, so the phone finds it after a restart without anyone logging in.' : 'Start in the background when you log in to this computer.';
  sw('notify', s.notify); sw('login', s.login_item); sw('artistPics', !!s.artist_pictures);
  renderCompanionUpdate(s);
  const addr = s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network';
  fill('pairRight', !s.services.phone ? badge('Off', 'warn') : linked(s) ? badge('Live', 'ok') : live ? badge('Connected', 'ok') : null);
  fill('pairCard', el('div', {class: 'small mute'}, 'A new phone pairs with this PIN (Hub → Devices & Sync → Add a computer):'),
    el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
    el('dl', {class: 'kv', style: 'margin:10px 0 14px'}, el('dt', {}, 'Address'), el('dd', {class: 'mono'}, addr), el('dt', {}, 'Phone'), el('dd', {}, live ? live.name + ' · ' + viaOf(live) : s.last_client ? s.last_client + (s.away ? ' · ' + s.away.title.toLowerCase() : ' (last seen)') : '—')),
    el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), '', 'undo')), qrPair(s));
  renderRemote(s);
  if (!$('dangerCard').childElementCount) fill('dangerCard', el('div', {class: 'opt', style: 'border-top:0;padding-top:0'},
    el('div', {}, el('div', {class: 't'}, 'Unpair everything'), el('div', {class: 'x'}, 'Every phone and every other computer needs the PIN again. To let go of just one, use Forget in Household or on the Hub.')),
    btn('Unpair…', async () => {
      const ok = await confirmPrompt({
        title: 'Unpair every phone and computer?',
        message: 'Each phone needs the new PIN or a QR code to reconnect, and each computer has to be added again. Transfers waiting are kept.',
        confirm: 'Unpair',
        cancel: 'Cancel',
        danger: true,
      });
      if (ok) post('/api/unpair');
    }, 'danger')));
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
    relayUi = null; fill('remoteRight');
    fill('remoteCard', el('div', {class: 'small mute'}, 'Not available in this build: libmaian_p2p is missing.'));
    return;
  }
  fill('remoteRight', r.connected ? badge('Connected' + (r.path ? ' · ' + r.path : ''), 'ok') : r.phone ? badge('Phone paired') : badge('No phone yet'));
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
      el('div', {class: 'small mute', style: 'margin-top:8px'}, 'A phone connected now is told before the computer moves. A phone that\'s away and not connected learns the new relay only at its next connection at home or over the cable, or from a new QR code.'));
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
  u.phone.textContent = r.connected && r.dial ? r.dial + (ms ? ' · ' + ms : '') : r.connected ? 'Connected · ' + (r.path || 'connecting') : !r.phone ? 'None set up yet: it sets itself up the first time the phone connects at home or over the cable' : live ? 'Connected at home (' + viaOf(live) + ')' : s.away ? s.away.title + ' · ' + awaySince(s.away).toLowerCase() : 'Not connected';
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
    : r.kept_apart ? 'This Wi-Fi keeps your phone and this computer apart. Opening a router port doesn\'t help here. For full speed use the USB cable, join the phone\'s hotspot, or switch the phone to mobile data.'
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
      message: 'The phone isn\'t connected now, so it can\'t be told. If it\'s away, it won\'t reach this computer until it connects at home or over the cable, or scans a new QR code.',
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

// The page's theme: Auto (follow macOS), Light or Dark. Kept in this
// browser, applied as soon as this module loads.
const THEME_KEY = 'maian.theme';
const themeNow = () => { try { const t = localStorage.getItem(THEME_KEY); return t === 'light' || t === 'dark' ? t : 'auto'; } catch (_) { return 'auto'; } };
function applyTheme(t = themeNow()) {
  if (t === 'auto') document.documentElement.removeAttribute('data-theme'); else document.documentElement.dataset.theme = t;
  const seg = document.getElementById('themeSeg');
  if (seg) for (const b of seg.children) { b.classList.toggle('on', b.dataset.t === t); b.setAttribute('aria-pressed', String(b.dataset.t === t)); }
}
applyTheme();

export function initSettings() {
  applyTheme();
  $('themeSeg').addEventListener('click', e => {
    const t = e.target.closest('[data-t]'), v = t && t.dataset.t;
    if (!v) return;
    try { if (v === 'auto') localStorage.removeItem(THEME_KEY); else localStorage.setItem(THEME_KEY, v); } catch (_) {}
    applyTheme(v);
  });
  // The rail and one section per group, built once.
  for (const [g, title, desc] of GROUPS) {
    const cards = el('div', {class: 'set-cards'});
    const sec = el('section', {class: 'sec set-group', id: 'sec-' + g, hidden: true},
      el('div', {class: 'sec-head'}, el('div', {}, el('h2', {}, title), el('p', {}, desc))), cards);
    const link = el('a', {href: '#settings/' + g, onclick: e => {
      e.preventDefault();
      if (link.classList.contains('dim')) { window.scrollTo({top: 0, behavior: 'smooth'}); return; }
      if (g === 'system') systemOpen = true;
      lastSub = app.sub = g;
      history.replaceState(null, '', '#settings/' + g);
      draw();
      sec.scrollIntoView({behavior: 'smooth', block: 'start'});
    }}, el('span', {}, title), el('span', {class: 'count num'}));
    sections[g] = {sec, cards, link};
    $('setGroups').append(sec);
    $('setRail').append(link);
  }
  $('notify').addEventListener('change', e => post('/api/notify', {on: e.target.checked}));
  $('cuAuto').addEventListener('change', e => post('/api/companion-update/auto', {on: e.target.checked}));
  $('artistPics').addEventListener('change', e => {
    if (app.S) app.S.artist_pictures = e.target.checked;
    if (e.target.checked) forgetArtists();
    post('/api/artist-pictures', {on: e.target.checked});
  });
  $('login').addEventListener('change', e => post('/api/login-item', {on: e.target.checked}));
  $('setOpenSound').addEventListener('click', () => go('audio'));
  $('setOpenCare').addEventListener('click', () => go('hub/care'));
  $('setRawCfg').addEventListener('click', openRawConfig);
  initLibraryFiles();
  initMcp();
  initPageAccess();
  let t = 0;
  $('setQ').addEventListener('input', e => { clearTimeout(t); t = setTimeout(() => { query = e.target.value; draw(); }, 120); });
  $('setDev').addEventListener('click', e => {
    const d = e.target.dataset && e.target.dataset.d;
    if (d == null) return;
    // Click the lit one again to see every setting.
    device = d === device ? '' : d; syncBar(); draw();
  });
  $('setRefresh').addEventListener('click', () => loadManifest());
  window.addEventListener('scroll', spy, {passive: true});
}
''';
