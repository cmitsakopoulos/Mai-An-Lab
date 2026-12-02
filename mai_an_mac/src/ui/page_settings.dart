/// Settings page module (`/js/pages/settings.js`).
const uiPageSettingsJs = r'''
import {app} from '/js/state.js';
import {
  $, post, el, hhmm, sw, fill, badge, btn, qrPair, viaOf, awaySince, linked,
  SVCS, toast,
} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

let relayUi = null;

export function renderSettings(s) {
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
}
''';
