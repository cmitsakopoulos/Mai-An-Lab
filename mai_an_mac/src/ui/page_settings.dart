/// Settings page module (`/js/pages/settings.js`): This Mac + manifest-driven Phone settings (B3).
const uiPageSettingsJs = r'''
import {app} from '/js/state.js';
import {
  $, post, el, hhmm, sw, fill, badge, btn, empty, qrPair, viaOf, awaySince,
  linked, SVCS, toast,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';
import {confirmPrompt, renderManifestForm, openSheet} from '/js/components.js';

let relayUi = null;
let tab = 'mac';
let phoneManifest = null;
let phoneLoading = false;
let phoneError = null;
let phoneFilter = '';
let phoneLastLive = false;
const busyKeys = new Set();
// Gemini models the phone listed for its saved key (Load Gemini models /
// Test connection): the model field becomes a list to pick from.
let geminiModels = null;

export function renderSettings(s) {
  const isPhone = tab === 'phone';
  $('settingsMac').hidden = isPhone;
  $('settingsPhone').hidden = !isPhone;
  for (const b of $('settingsTabs').children) b.classList.toggle('on', b.dataset.t === tab);
  $('settingsSub').textContent = isPhone
    ? 'Live settings from the phone. Changes apply right away; secrets are write-only.'
    : 'How this Mac behaves, how the phone reaches it, and what runs in the background.';

  if (isPhone) {
    renderPhoneSettings(s);
    return;
  }

  const live = app.live;
  const box = $('svcs'); let on = 0;
  SVCS.forEach(([id, title, desc, status]) => {
    const v = !!s.services[id]; if (v) on++;
    let tile = box.querySelector('[data-svc="' + id + '"]');
    if (!tile) {
      tile = el('label', {class: 'svc', 'data-svc': id},
        el('div', {class: 'd'}, el('div', {class: 't'}, title), el('div', {class: 'x'}, desc), el('div', {class: 's'}, el('span', {class: 'dot'}), el('span', {}))),
        el('span', {class: 'switch'}, el('input', {type: 'checkbox', onchange: e => setService(id, e.target)}), el('span', {})));
      box.append(tile);
    }
    const input = tile.querySelector('input');
    if (document.activeElement !== input) input.checked = v;
    const [cls, text] = status(s);
    const st = tile.querySelector('.s'); st.className = 's ' + cls; st.lastChild.textContent = text;
    tile.classList.toggle('dis', ((id === 'beacon' || id === 'usb') && !s.services.phone) || (id === 'gentle' && !s.services.offload));
  });
  fill('svcRight', badge(on + ' of ' + SVCS.length + ' on'));
  sw('notify', s.notify); sw('login', s.login_item);
  const addr = s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network';
  fill('pairRight', !s.services.phone ? badge('Off', 'warn') : linked(s) ? badge('Live', 'ok') : live ? badge('Connected', 'ok') : null);
  fill('pairCard', el('div', {class: 'small mute'}, 'A new phone pairs with this PIN (Settings → Companion & Sync → Find Mac):'),
    el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
    el('dl', {class: 'kv', style: 'margin:10px 0 14px'}, el('dt', {}, 'Address'), el('dd', {class: 'mono'}, addr), el('dt', {}, 'Phone'), el('dd', {}, live ? live.name + ' · ' + viaOf(live) : s.last_client ? s.last_client + (s.away ? ' · ' + s.away.title.toLowerCase() : ' (last seen)') : '—')),
    el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), '', 'undo')), qrPair(s));
  renderRemote(s);
  fill('dangerCard', el('div', {class: 'opt', style: 'border-top:0;padding-top:0'},
    el('div', {}, el('div', {class: 't'}, 'Unpair every phone'), el('div', {class: 'x'}, 'Each phone forgets this Mac and needs the PIN again. Transfers waiting for it are kept.')),
    btn('Unpair…', async () => {
      const ok = await confirmPrompt({
        title: 'Unpair every phone?',
        message: 'Each phone forgets this Mac and needs a new PIN or QR code to reconnect.',
        confirm: 'Unpair',
        cancel: 'Cancel',
        danger: true,
      });
      if (ok) post('/api/unpair');
    }, 'danger')));
}

// ── Phone settings (B3, manifest-driven over RPC) ──
function renderPhoneSettings(s) {
  const canManifest = rpcCan(s, 'settings.manifest');
  if (canManifest && !phoneLastLive) {
    phoneManifest = null;
    phoneError = null;
  }
  phoneLastLive = canManifest;

  $('phoneSettingsBar').hidden = !canManifest;
  if (!canManifest) {
    const why = app.live
      ? app.live.name + ' needs an update to expose its settings over the live link.'
      : 'Connect the phone (or turn on Stay reachable) to view and edit its settings here.';
    fill('phoneSettingsBody', el('div', {class: 'card'}, empty('sliders', 'Phone settings are offline', why)));
    return;
  }

  if (!phoneManifest && !phoneLoading && !phoneError) {
    loadPhoneManifest();
    return;
  }
  drawPhoneManifest();
}

async function loadPhoneManifest(silent = false) {
  if (phoneLoading) return;
  phoneLoading = true;
  phoneError = null;
  if (!silent && !phoneManifest) {
    fill('phoneSettingsBody', el('div', {class: 'card'}, empty('sliders', 'Loading phone settings…', 'Fetching the manifest from the phone.')));
  }
  try {
    phoneManifest = await rpcCall('settings.manifest', {}, {timeoutMs: 8000});
  } catch (e) {
    phoneError = e.message || 'Could not load settings from the phone';
  } finally {
    phoneLoading = false;
    if (tab === 'phone') drawPhoneManifest();
  }
}

function drawPhoneManifest() {
  if (phoneError) {
    fill('phoneSettingsBody', el('div', {class: 'card'}, empty('alert', 'Could not load phone settings', phoneError),
      el('div', {class: 'btns', style: 'justify-content:center;margin-top:10px'}, btn('Try again', () => loadPhoneManifest(), 'primary', 'refresh'))));
    return;
  }
  if (!phoneManifest) return;
  const q = phoneFilter.trim().toLowerCase();
  const sections = (phoneManifest.sections || []).map(sec => {
    if (!q) return sec;
    const fields = (sec.fields || []).filter(f =>
      [sec.title, f.label, f.description, f.help, f.key, f.phoneOnlyReason].filter(Boolean).join(' ').toLowerCase().includes(q));
    return fields.length ? {...sec, fields} : null;
  }).filter(Boolean);

  $('phoneSettingsMeta').textContent = (app.live ? app.live.name + ' · ' : '') + 'rev ' + phoneManifest.rev;
  if (!sections.length) {
    fill('phoneSettingsBody', el('div', {class: 'card'}, empty('search', 'No phone settings match', 'Try a different filter.')));
    return;
  }

  const shown = sections.map(sec => ({...sec, fields: (sec.fields || []).map(f =>
    f.key === 'assistant.gemini_model' && geminiModels ? {...f, type: 'enum', options: geminiModels} : f)}));
  fill('phoneSettingsBody', renderManifestForm(shown, {
    busyKeys,
    onAction: (key, field) => runPhoneAction(key, field),
    onChange: async (key, value, field) => {
      if (!phoneManifest) return false;
      busyKeys.add(key);
      try {
        const res = await rpcCall('settings.set', {key, value, baseRev: phoneManifest.rev}, {timeoutMs: 10000});
        phoneManifest.rev = res.rev;
        updateLocalField(key, field.type === 'secret' ? {isSet: !!res.isSet} : {value: res.value});
        toast(field.type === 'secret'
          ? (res.isSet ? field.label + ' updated on phone' : field.label + ' cleared on phone')
          : 'Saved on phone', {tone: 'ok'});
        drawPhoneManifest();
        return true;
      } catch (e) {
        if (e.code === 'conflict') {
          toast('Settings changed on the phone — refreshed', {tone: 'bad'});
          await loadPhoneManifest(true);
        } else {
          toast(e.message || 'The phone refused that change', {tone: 'bad'});
        }
        return false;
      } finally {
        busyKeys.delete(key);
      }
    },
  }), rawConfigCard(q));
}

/// A manifest action the phone runs (`field.rpc`): Test connection, Load
/// Gemini models.
async function runPhoneAction(key, field) {
  if (!field.rpc || busyKeys.has(key)) return;
  busyKeys.add(key);
  drawPhoneManifest();
  try {
    const res = await rpcCall(field.rpc, {}, {timeoutMs: 45000});
    if (res && Array.isArray(res.models) && res.models.length) geminiModels = res.models;
    if (res && res.message) toast(res.message, {tone: res.ok === false ? 'bad' : 'ok'});
    else if (res && res.models) toast(res.models.length + ' Gemini models available.', {tone: 'ok'});
  } catch (e) {
    toast(e.message || 'The phone could not do that', {tone: 'bad'});
  } finally {
    busyKeys.delete(key);
    drawPhoneManifest();
  }
}

// ── Raw config.toml (Settings → Advanced on the phone) ──
function rawConfigCard(q) {
  if (!rpcCan(app.S, 'config.raw_read')) return null;
  if (q && !'raw configuration config.toml advanced toml file'.includes(q)) return null;
  return el('div', {class: 'card', style: 'margin-top:16px'},
    el('div', {class: 'head'}, el('div', {}, el('h2', {}, 'Raw configuration'), el('div', {class: 'sub'}, 'Edits the phone\'s config.toml directly; saved exactly as typed.'))),
    el('div', {class: 'btns'}, btn('Edit config.toml…', openRawConfig, '', 'file')));
}

async function openRawConfig() {
  const area = el('textarea', {class: 'cfg-editor', spellcheck: 'false', autocomplete: 'off', 'aria-label': 'config.toml'});
  let original = '';
  const saveBtn = btn('Save configuration', async () => {
    saveBtn.disabled = true;
    try {
      const res = await rpcCall('config.raw_save', {text: area.value}, {timeoutMs: 15000});
      original = area.value;
      if (res.warning) toast(res.warning, {tone: 'bad'});
      else toast('Configuration saved.', {tone: 'ok'});
      loadPhoneManifest(true);
      sheet.close();
    } catch (e) {
      toast('Save failed: ' + (e.message || e), {tone: 'bad'});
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
  if (!phoneManifest) return;
  for (const sec of (phoneManifest.sections || [])) {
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
    const root = el('div', {},
      el('div', {class: 'small mute'}, 'When the phone and this Mac can\'t reach each other directly, the link goes through a relay. The link is end-to-end encrypted: the relay\'s operator sees which two devices talk and when, never what they say. n0\'s public relays are the default; run your own iroh-relay to keep even that to yourself.'),
      el('dl', {class: 'kv', style: 'margin:12px 0'}, el('dt', {}, 'Phone'), phone, el('dt', {}, 'Relay'), using, el('dt', {}, 'Connected to'), home, checkT, check),
      el('div', {class: 'btns', style: 'flex-wrap:wrap'}, input, save, back),
      el('div', {class: 'small mute', style: 'margin-top:8px'}, 'A phone connected now is told before the Mac moves. A phone that\'s away and not connected learns the new relay only at its next connection at home or over the cable, or from a new QR code.'));
    relayUi = {root, using, home, phone, check, checkT, input, save, back};
    card.replaceChildren(root);
  }
  const u = relayUi;
  u.using.textContent = r.relay ? r.relay : 'n0\'s public relays (default)';
  u.using.className = r.relay ? 'mono ell' : 'ell';
  u.home.textContent = r.home_relay ? r.home_relay.replace(/\/$/, '') : r.running ? 'connecting…' : 'not running (no phone paired)';
  u.back.hidden = !r.relay;
  u.phone.textContent = r.connected ? 'Connected · ' + (r.path || 'connecting') : !r.phone ? 'None set up yet: it sets itself up the first time the phone connects at home or over the cable' : live ? 'Connected at home (' + viaOf(live) + ')' : s.away ? s.away.title + ' · ' + awaySince(s.away).toLowerCase() : 'Not connected';
  const c = r.relay_check;
  u.check.textContent = !c ? '' : (c.ok ? 'The relay answers' : c.error || 'The relay doesn\'t answer') + ' · checked ' + hhmm(c.at);
  u.check.style.color = c && !c.ok ? 'var(--bad)' : '';
  u.check.hidden = u.checkT.hidden = !c;
}

async function setRelay(url) {
  const r = app.S && app.S.remote, u = relayUi;
  if (!u) return;
  if (!url && !r.relay) return;
  if (r.phone && !r.connected) {
    const ok = await confirmPrompt({
      title: 'Change relay while phone is away?',
      message: 'The phone isn\'t connected now, so it can\'t be told. If it\'s away, it won\'t reach this Mac until it connects at home or over the cable, or scans a new QR code.',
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
  if (res._ok) { u.input.value = ''; toast(url ? 'Now using the relay at ' + url : 'Back on n0\'s public relays'); }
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
  $('notify').addEventListener('change', e => post('/api/notify', {on: e.target.checked}));
  $('login').addEventListener('change', e => post('/api/login-item', {on: e.target.checked}));
  $('settingsTabs').addEventListener('click', e => {
    const t = e.target.dataset && e.target.dataset.t;
    if (!t || t === tab) return;
    tab = t;
    if (app.S) renderSettings(app.S);
  });
  $('phoneSettingsQ').addEventListener('input', e => {
    phoneFilter = e.target.value;
    drawPhoneManifest();
  });
  $('phoneSettingsRefresh').addEventListener('click', () => loadPhoneManifest());
}
''';
