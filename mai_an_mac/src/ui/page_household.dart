/// Settings → Household (`/js/household.js`, 5.0 C.2–C.5): the other
/// computers this one shares its library with, pairing with one more by
/// its address and PIN, and every device paired here, each removable.
const uiHouseholdJs = r'''
import {$, el, fill, badge, btn, post, get, toast, agoMs} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

let rev = null, info = null, loading = false, adding = false, open = false;

/// Called with every state: fetches again when the household changed or
/// a round started or ended.
export function renderHousehold(s) {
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
  const go = btn(adding ? 'Pairing…' : 'Pair', async () => {
    if (adding) return;
    if (!address.value.trim() || !pin.value.trim()) { toast('Type its address and PIN', {tone: 'bad'}); return; }
    adding = true; go.disabled = true; go.lastChild.textContent = 'Pairing…';
    try {
      const r = await post('/api/household/add', {address: address.value, pin: pin.value});
      if (r._ok) { info = r; open = false; toast('Paired: the library syncs now'); }
    } finally { adding = false; draw(); }
  }, '', 'plus');
  pin.addEventListener('keydown', e => { if (e.key === 'Enter') go.click(); });
  return el('div', {style: 'padding:10px 0'},
    el('div', {class: 'small mute', style: 'padding-bottom:8px'}, 'On the other computer, open Settings → Household to see its address and PIN.'),
    el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, address, pin, go,
      btn('Cancel', () => { open = false; draw(); }, 'ghost')));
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
  if (r._ok) { info = r; draw(); toast('Synced'); }
}

async function removeComputer(c) {
  const ok = await confirmPrompt({title: 'Remove ' + c.name + '?', message: 'The two stop sharing the library. What each has stays. Adding it again needs its PIN.', confirm: 'Remove', danger: true});
  if (!ok) return;
  const d = (info.devices || []).find(x => x.uid === c.uid);
  const r = d ? await post('/api/household/remove', {id: d.id}) : await post('/api/household/remove', {uid: c.uid});
  if (r._ok) { info = r; draw(); toast(c.name + ' is removed'); }
}

async function removeDevice(d) {
  const ok = await confirmPrompt({title: 'Remove ' + (d.name || 'this device') + '?', message: 'Its key stops working here. It needs the PIN to pair again. Other devices stay paired.', confirm: 'Remove', danger: true});
  if (!ok) return;
  const r = await post('/api/household/remove', {id: d.id});
  if (r._ok) { info = r; draw(); toast((d.name || 'The device') + ' is removed'); }
}
''';
