/// Settings → Party (`/js/party.js`, PLAN_FRIENDS F5): start a party on
/// this computer, show its QR code and link, see the guests and what they
/// added, change what guests may do, and end it. Songs play here; guests
/// get a page with song names only. The phone's Friends page has the same.
const uiPartyJs = r'''
import {el, fill, badge, btn, post, notify, copyText} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

let rev = null, info = null, loading = false, busy = false;
const form = {hours: 4, add: true, skip: true};

/// Called with every state: fetches again when the party changed.
export function renderParty(s) {
  const p = s.party || {};
  if (!p.can) { fill('partyRight', null); fill('partyBody', el('div', {class: 'small mute', style: 'padding:6px 0'}, 'The server doesn\'t play music, so parties are hosted by a Companion or a phone.')); return; }
  const r = p.on ? p.rev : 'off';
  if (r !== rev && !loading) load(r);
}

async function load(r) {
  loading = true;
  try { info = await post('/api/party/state', {}); rev = r; } catch (_) { /* next state tries again */ } finally { loading = false; draw(); }
}

async function act(action, body) {
  if (busy) return null;
  busy = true;
  try {
    const r = await post('/api/party/' + action, body || {});
    if (r._ok) info = r;
    return r;
  } finally { busy = false; draw(); }
}

const row = (...kids) => el('div', {class: 'row', style: 'gap:8px;padding:6px 0'}, ...kids);
const toggle = (label, key) => {
  const c = el('input', {type: 'checkbox'}); c.checked = form[key];
  c.onchange = () => { form[key] = c.checked; };
  return el('label', {class: 'row small', style: 'gap:8px;padding:4px 0'}, c, label);
};

function startForm() {
  const hours = el('select', {}, ...[1, 2, 4, 6, 8, 12].map(h => { const o = el('option', {value: h}, h === 1 ? '1 hour' : h + ' hours'); if (h === form.hours) o.selected = true; return o; }));
  hours.onchange = () => { form.hours = +hours.value; };
  return el('div', {},
    el('div', {class: 'small mute', style: 'padding:4px 0 8px'}, 'Guests on this Wi-Fi scan a code and open a page: they search your music by name, add songs to the queue here and vote to skip. No app needed. They never get files, streams or cover art, and the link stops working when the party ends.'),
    toggle('Guests may add songs', 'add'),
    toggle('Guests may vote to skip (half of them, at least two)', 'skip'),
    row(el('span', {class: 'small'}, 'Ends after'), hours),
    row(btn('Start the party', async () => {
      const r = await act('start', {hours: form.hours, add: form.add, skip: form.skip});
      if (r && r._ok) notify('The party is on. Songs play on this computer.');
    }, '', 'play')));
}

function partyView() {
  const p = info, rules = p.rules || {};
  const box = el('div', {class: 'qrbox'});
  if (p.svg) box.innerHTML = p.svg;
  const ends = new Date(p.ends_at);
  const guests = p.guests || [], added = p.added || [];
  const labels = {waiting: 'sending', sent: 'queued', played: 'played', gone: 'taken out'};
  const flip = (key, label) => {
    const c = el('input', {type: 'checkbox'}); c.checked = !!rules[key];
    c.onchange = () => act('rules', {...rules, [key]: c.checked});
    return el('label', {class: 'row small', style: 'gap:8px;padding:2px 0'}, c, label);
  };
  return el('div', {},
    el('div', {class: 'qrpair'}, p.svg ? box : null, el('div', {class: 'grow'},
      el('div', {class: 'small'}, 'Guests on this Wi-Fi scan the code, or open:'),
      p.url ? el('div', {class: 'tiny mono', style: 'padding:4px 0;word-break:break-all'}, p.url) : null,
      el('div', {class: 'row', style: 'gap:8px;padding:4px 0'},
        p.url ? btn('Copy link', () => copyText(p.url), 'ghost') : null,
        btn('An hour longer', () => act('longer', {hours: 1}), 'ghost')),
      el('div', {class: 'tiny mute'}, 'Ends at ' + ends.toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}) + '. Songs play on this computer.'))),
    flip('add', 'Guests may add songs'),
    flip('skip', 'Guests may vote to skip' + (p.votes ? ' (' + p.votes + ' of ' + p.need + ' votes now)' : '')),
    el('h3', {class: 'small', style: 'margin:12px 0 4px'}, guests.length ? (guests.length === 1 ? '1 guest' : guests.length + ' guests') : 'No guests yet'),
    ...guests.map(g => row(el('div', {class: 'grow small'}, g.name, ' ', g.here ? null : badge('away', 'dev'),
      el('span', {class: 'tiny mute'}, g.added ? ' · added ' + g.added : '')),
      btn('Remove', async () => {
        if (await confirmPrompt({title: 'Remove ' + g.name + '?', message: 'Their page stops working and the songs they\'re still sending are dropped.', confirm: 'Remove'})) act('remove', {guest: g.id});
      }, 'ghost'))),
    added.length ? el('h3', {class: 'small', style: 'margin:12px 0 4px'}, 'Added by guests') : null,
    ...added.map(a => row(el('div', {class: 'grow small'}, a.title + (a.artist ? ' · ' + a.artist : ''),
      el('div', {class: 'tiny mute'}, 'from ' + a.by + ' · ' + (labels[a.state] || a.state))))),
    row(btn('End the party', async () => {
      if (await confirmPrompt({title: 'End the party?', message: 'The guests\' page stops working. What\'s queued here stays.', confirm: 'End it'})) act('stop');
    }, 'ghost')));
}

function draw() {
  if (!info) return;
  fill('partyRight', info.on ? badge((info.guests || []).length ? 'On · ' + info.guests.length + ' guests' : 'On', 'ok') : null);
  fill('partyBody', info.on ? partyView() : startForm());
}
''';
