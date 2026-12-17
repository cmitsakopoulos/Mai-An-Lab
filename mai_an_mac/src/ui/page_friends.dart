/// Settings → Friends (`/js/friends.js`, PLAN_FRIENDS F1): this
/// household's name for friends, the invite (QR code and link), adding by
/// a link, requests to accept, and each friend with what they may see.
/// The phone's Friends page shows the same.
const uiFriendsJs = r'''
import {el, fill, badge, btn, post, get, notify, agoMs, copyText, fieldError, clock} from '/js/core.js';
import {confirmPrompt, openSheet} from '/js/components.js';
import {app} from '/js/state.js';

let rev = null, info = null, loading = false, invite = null, adding = false, busy = false, renaming = false;

/// Called with every state: fetches again when friends changed.
export function renderFriends(s) {
  const r = (s.friends || {}).rev;
  if (r !== rev && !loading) load(r);
}

async function load(r) {
  loading = true;
  try { info = await get('/api/friends'); rev = r; } catch (_) { /* next state tries again */ } finally { loading = false; draw(); }
}

async function act(action, body, done) {
  if (busy) return null;
  busy = true;
  try {
    const r = await post('/api/friends/' + action, body || {});
    if (r._ok) { info = r; if (done) done(r); }
    return r;
  } finally { busy = false; draw(); }
}

const GRANTS = [
  ['cards', 'Send me song cards', 'A song they think you should hear: its name and artist, never the file.'],
  ['library', 'See my whole song list', 'Every song name in your library. Off, they see only playlists you share.'],
  ['now_playing', 'See what I\'m playing', 'The song playing here right now, while it plays.'],
  ['listen_along', 'Listen along', 'They play the same song on their own copy, in step with you.'],
];

/// What [f] may see, in one line.
function canSee(f) {
  const g = f.grants || {};
  const parts = [];
  if (g.library) parts.push('your whole song list'); else parts.push('only playlists you share');
  if (g.now_playing) parts.push('what you\'re playing');
  if (g.listen_along) parts.push('listening along');
  if (g.cards === false) parts.push('no song cards');
  return parts.join(' · ');
}

function nameForm() {
  const input = el('input', {type: 'text', placeholder: 'Like "The Smiths at No. 12"', 'aria-label': 'Household name', maxlength: '80', autocomplete: 'off', style: 'flex:1;min-width:200px'});
  if (info.name) input.value = info.name;
  let row;
  const save = btn('Save', async () => {
    if (!input.value.trim()) { fieldError([input], 'Type a name', row); return; }
    await act('name', {name: input.value}, () => { renaming = false; notify('Friends see “' + input.value.trim() + '”'); });
  });
  input.addEventListener('keydown', e => { if (e.key === 'Enter') save.click(); });
  row = el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, input, save, info.name ? btn('Cancel', () => { renaming = false; draw(); }, 'ghost') : null);
  return el('div', {style: 'padding:6px 0 10px'},
    el('div', {class: 'small', style: 'padding-bottom:8px'}, 'What should friends call your household? Every device here uses this name.'),
    row);
}

function inviteBox() {
  const box = el('div', {class: 'qrbox'});
  if (invite.svg) box.innerHTML = invite.svg;
  return el('div', {class: 'qrpair', style: 'margin:8px 0'}, invite.svg ? box : null, el('div', {class: 'grow'},
    el('div', {class: 't'}, 'Show this to a friend'),
    el('div', {class: 'small mute'}, 'In Mai An on their phone: Friends → Scan. On a Companion: Settings → Friends → Add with a link. It works for 10 minutes, from anywhere, while this computer is on.'),
    el('div', {class: 'btns', style: 'margin-top:10px'},
      btn('Copy link', () => copyText(invite.link, 'Invite link copied'), 'ghost', 'copy'),
      btn('Close', async () => { await act('invite/close'); invite = null; draw(); }, 'ghost'))));
}

function addForm() {
  const input = el('input', {type: 'text', placeholder: 'maian://friend?…', 'aria-label': 'Invite link', autocomplete: 'off', spellcheck: 'false', style: 'flex:1;min-width:220px'});
  let row;
  const go = btn('Add', async () => {
    if (!input.value.trim()) { fieldError([input], 'Paste the link they sent', row); return; }
    go.disabled = true;
    await act('add', {link: input.value}, r => { adding = false; notify('Asked ' + (r.added || 'them') + '. They need to accept.'); });
    go.disabled = false;
  }, '', 'plus');
  input.addEventListener('keydown', e => { if (e.key === 'Enter') go.click(); });
  row = el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, input, go, btn('Cancel', () => { adding = false; draw(); }, 'ghost'));
  return el('div', {style: 'padding:8px 0'},
    el('div', {class: 'small mute', style: 'padding-bottom:8px'}, 'Paste the invite link a friend copied from their Friends page.'),
    row);
}

function seen(f) {
  if (f.state === 'pendingOut') return 'Waiting for them to accept';
  if (f.state === 'pendingIn') return 'Wants to be friends';
  const bits = [];
  bits.push(f.last_seen ? 'in touch ' + agoMs(f.last_seen) : 'not in touch yet');
  if (f.waiting) bits.push(f.waiting + ' waiting to go');
  return bits.join(' · ');
}

function friendRow(f) {
  const title = f.name + (f.household && f.household !== f.name ? ' (' + f.household + ')' : '');
  let actions;
  if (f.state === 'pendingIn') {
    actions = [btn('Accept', () => act('accept', {identity: f.identity}, () => notify('You and ' + f.name + ' are friends'))),
      btn('Decline', () => act('decline', {identity: f.identity}), 'ghost')];
  } else if (f.state === 'pendingOut') {
    actions = [btn('Cancel', () => remove(f, true), 'ghost')];
  } else {
    actions = [btn('Details', () => details(f), 'ghost')];
  }
  return el('div', {class: 'row', style: 'gap:8px;padding:8px 0'},
    el('div', {class: 'grow'},
      el('div', {}, title, ' ', f.state === 'pendingIn' ? badge('Request', 'warn') : null),
      el('div', {class: 'tiny mute'}, seen(f) + (f.state === 'friend' ? ' · sees ' + canSee(f) : ''))),
    ...actions);
}

function details(f) {
  const name = el('input', {type: 'text', 'aria-label': 'Name', maxlength: '80', value: f.name, style: 'width:100%'});
  const toggles = GRANTS.map(([k, t, x]) => {
    const on = el('input', {type: 'checkbox'});
    const g = f.grants || {};
    on.checked = k === 'cards' ? g.cards !== false : !!g[k];
    on.addEventListener('change', () => act('grants', {identity: f.identity, [k]: on.checked}, r => {
      const now = (r.friends || []).find(x => x.identity === f.identity);
      if (now) { f = now; summary.textContent = 'They see ' + canSee(f) + '.'; }
    }));
    return el('label', {class: 'opt', style: 'cursor:pointer'}, el('div', {}, el('div', {class: 't'}, t), el('div', {class: 'x'}, x)), el('span', {class: 'switch'}, on, el('span', {})));
  });
  const summary = el('div', {class: 'small', style: 'padding:6px 0'}, 'They see ' + canSee(f) + '.');
  const sheet = openSheet({
    title: f.name,
    subtitle: f.household && f.household !== f.name ? 'Their household calls itself ' + f.household : 'Friends since ' + new Date(f.added_at).toLocaleDateString(),
    body: el('div', {},
      el('div', {class: 'small', style: 'font-weight:600;padding-bottom:4px'}, 'Name'),
      name,
      el('div', {class: 'small', style: 'font-weight:600;padding:14px 0 4px'}, 'What ' + f.name + ' can do'),
      summary,
      ...toggles,
      el('div', {class: 'tiny mute', style: 'padding-top:10px'}, 'Never shared with friends: your files, your logins, your downloads, or where your devices are.')),
    actions: [
      btn('Remove friend', async () => { if (await remove(f)) sheet.close(); }, 'danger'),
      btn('Done', async () => {
        if (name.value.trim() && name.value.trim() !== f.name) await act('rename', {identity: f.identity, name: name.value});
        sheet.close();
      }),
    ],
  });
}

async function remove(f, pending) {
  const ok = await confirmPrompt({
    title: pending ? 'Cancel the request to ' + f.name + '?' : 'Remove ' + f.name + '?',
    message: pending ? 'They won\'t see it anymore.' : 'Everything you hold from them goes, on every device here. They can\'t reach your household until you add each other again.',
    confirm: pending ? 'Cancel request' : 'Remove', danger: !pending,
  });
  if (!ok) return false;
  await act('remove', {identity: f.identity}, () => notify(pending ? 'Request cancelled' : f.name + ' is removed'));
  return true;
}

function relayRow() {
  const on = el('input', {type: 'checkbox'});
  on.checked = info.relay_only !== false;
  on.addEventListener('change', () => act('relay_only', {on: on.checked}));
  return el('label', {class: 'opt', style: 'cursor:pointer'},
    el('div', {}, el('div', {class: 't'}, 'Hide our address from friends'),
      el('div', {class: 'x'}, 'Friend messages go through a relay, so friends never learn where your devices are. Off, devices may connect directly: a little quicker for listening along. For the whole household.')),
    el('span', {class: 'switch'}, on, el('span', {})));
}

function rotateBanner() {
  return el('div', {style: 'margin:8px 0;padding:10px;border:1px solid var(--line);border-radius:10px'},
    el('div', {class: 'small', style: 'font-weight:600'}, 'A device left this household'),
    el('div', {class: 'small mute', style: 'padding:4px 0 8px'}, 'It may still know the household\'s friend key. Make a new key: friends move to it on their own, and the old one stops working.'),
    el('div', {class: 'btns'},
      btn('Make a new key', () => act('rotate', {}, () => notify('New friend key made; friends are told')), '', 'refresh'),
      btn('Not now', () => act('rotate/dismiss'), 'ghost')));
}

// ── Song cards (F2) ──

/// Send to a friend…: the song behind [ref] (a phone path or song:<id>),
/// with a note and, from Now playing, where to start.
export async function sendToFriend(ref, what, startMs) {
  let now;
  try { now = await get('/api/friends'); } catch (_) { notify('Friends aren\'t ready yet', {kind: 'problem'}); return; }
  const fs = (now.friends || []).filter(f => f.state === 'friend' && f.cards !== false);
  if (!fs.length) { notify('Add a friend first: Settings → Friends', {kind: 'problem'}); return; }
  const picks = fs.map(f => {
    const on = el('input', {type: 'checkbox'});
    if (fs.length === 1) on.checked = true;
    return [f, on, el('label', {class: 'opt', style: 'cursor:pointer'},
      el('div', {}, el('div', {class: 't'}, f.name), el('div', {class: 'x'}, f.last_seen ? 'in touch ' + agoMs(f.last_seen) : 'not in touch yet')),
      el('span', {class: 'switch'}, on, el('span', {})))];
  });
  const note = el('textarea', {rows: '3', maxlength: '500', placeholder: 'A note (optional)', 'aria-label': 'Note', style: 'width:100%;resize:vertical'});
  const from = el('input', {type: 'checkbox'});
  from.checked = startMs > 5000;
  const sheet = openSheet({
    title: 'Send to a friend',
    subtitle: what,
    body: el('div', {},
      ...picks.map(p => p[2]),
      el('div', {style: 'padding-top:10px'}, note),
      startMs > 5000 ? el('label', {class: 'row', style: 'gap:8px;padding-top:8px;cursor:pointer'}, from, el('span', {class: 'small'}, 'Start from ' + clock(startMs))) : null,
      el('div', {class: 'tiny mute', style: 'padding-top:10px'}, 'They get the song\'s name and artist, and play it from their own library or find it themselves. The music itself never leaves your household.')),
    actions: [
      btn('Cancel', () => sheet.close(), 'ghost'),
      btn('Send', async () => {
        const to = picks.filter(p => p[1].checked).map(p => p[0].identity);
        if (!to.length) { notify('Pick a friend', {kind: 'problem'}); return; }
        const r = await post('/api/friends/send', {to, ref, note: note.value, start_ms: from.checked ? Math.round(startMs) : null});
        if (!r._ok) return;
        sheet.close();
        if (r.held) notify(r.sent ? 'Sent. It goes to the others when they\'re online.' : 'It goes when they\'re online.');
        else notify('Sent');
      }, '', 'send'),
    ],
  });
}

function cardRow(c, sheet) {
  const m = c.match || {}, song = c.song || {};
  const where = m.where || 'none';
  const ref = m.song ? 'song:' + m.song : null;
  const play = () => {
    if (!ref) return;
    post('/api/friends/inbox/read', {key: c.key});
    app.playPaths([ref], 0, '“' + song.title + '”');
    if (c.start_ms) setTimeout(() => post('/api/now/cmd', {op: 'seek', ms: c.start_ms}), 700);
    sheet.close();
  };
  const find = () => {
    post('/api/friends/inbox/read', {key: c.key});
    sheet.close();
    app.searchOnline([song.artist, song.title].filter(Boolean).join(' '), 'qobuz');
  };
  const tag = where === 'none' ? badge('Not in your library', 'dev')
    : m.confidence === 'probable' ? badge('Probably', 'warn') : null;
  return el('div', {class: 'row', style: 'gap:10px;padding:8px 0;border-bottom:1px solid var(--line)' + (where === 'none' ? ';opacity:.75' : '')},
    el('div', {class: 'grow'},
      el('div', {style: c.read ? '' : 'font-weight:600'}, song.title, song.artist ? ' · ' + song.artist : '', ' ', tag),
      el('div', {class: 'tiny mute'}, 'From ' + c.from + ' · ' + agoMs(c.at) + (c.start_ms ? ' · from ' + clock(c.start_ms) : '')),
      c.note ? el('div', {class: 'small', style: 'padding-top:4px;white-space:pre-wrap'}, '“' + c.note + '”') : null),
    ref ? btn('Play', play, '', 'play') : btn('Find this', find, 'ghost', 'search'),
    m.confidence === 'probable' ? btn('Not this one', async () => { await post('/api/friends/inbox/not_this', {key: c.key}); refresh(); }, 'ghost') : null,
    btn('', async () => { await post('/api/friends/inbox/delete', {key: c.key}); refresh(); }, 'icon', 'x'));
  function refresh() { sheet.reload(); }
}

function sentRow(c) {
  const st = c.state === 'delivered' ? badge('Delivered', 'ok')
    : c.state === 'refused' ? badge('Not accepted', 'bad') : badge('Waiting', 'warn');
  return el('div', {class: 'row', style: 'gap:10px;padding:8px 0;border-bottom:1px solid var(--line)'},
    el('div', {class: 'grow'},
      el('div', {}, c.title, c.artist ? ' · ' + c.artist : ''),
      el('div', {class: 'tiny mute'}, 'To ' + c.to + ' · ' + agoMs(c.at) + (c.state === 'refused' ? ' · they don\'t take song cards' : c.state === 'waiting' ? ' · goes when they\'re online' : ''))),
    st);
}

/// Songs from friends: the inbox, and what this household sent.
export async function openInbox() {
  let tab = 'in';
  const sheet = openSheet({title: 'Songs from friends', subtitle: 'Each plays from your own library. Not there? Find it in Search.', body: el('div', {class: 'small mute'}, 'Loading…'), width: '640px'});
  sheet.reload = async () => {
    let r;
    try { r = await post('/api/friends/inbox', {}); } catch (_) { return; }
    if (!r._ok) return;
    const inbox = r.inbox || [], sent = r.sent || [];
    const tabs = el('div', {class: 'row', style: 'gap:6px;padding-bottom:8px'},
      btn('Received' + (inbox.length ? ' (' + inbox.length + ')' : ''), () => { tab = 'in'; sheet.reload(); }, tab === 'in' ? 'chip on' : 'chip'),
      btn('Sent' + (sent.length ? ' (' + sent.length + ')' : ''), () => { tab = 'out'; sheet.reload(); }, tab === 'out' ? 'chip on' : 'chip'));
    const list = tab === 'in'
      ? (inbox.length ? inbox.map(c => cardRow(c, sheet)) : [el('div', {class: 'small mute', style: 'padding:10px 0'}, 'Nothing yet. When a friend sends you a song, it shows here.')])
      : (sent.length ? sent.map(sentRow) : [el('div', {class: 'small mute', style: 'padding:10px 0'}, 'Send a song from its menu in the Library: Send to a friend.')]);
    sheet.setBody([tabs, ...list]);
    sheet.setActions([
      tab === 'in' && inbox.some(c => !c.read) ? btn('Mark all read', async () => { await post('/api/friends/inbox/read', {}); sheet.reload(); }, 'ghost') : null,
      btn('Done', () => sheet.close()),
    ]);
  };
  sheet.reload();
}

function draw() {
  if (!info) return;
  const fs = info.friends || [];
  const friends = fs.filter(f => f.state === 'friend');
  const asks = fs.filter(f => f.state === 'pendingIn');
  fill('friRight', asks.length ? badge(asks.length === 1 ? '1 request' : asks.length + ' requests', 'warn')
    : info.unread ? badge(info.unread === 1 ? '1 new song' : info.unread + ' new songs', 'acc')
    : friends.length ? badge(friends.length === 1 ? '1 friend' : friends.length + ' friends', 'ok') : null);
  if (info.available === false) {
    fill('friBody', el('div', {class: 'small mute', style: 'padding:6px 0'}, 'Friends can\'t run on this computer: its link library is missing.'));
    return;
  }
  if (!info.name || (renaming && info.can_sign)) {
    fill('friBody', info.can_sign ? nameForm()
      : el('div', {class: 'small mute', style: 'padding:6px 0'}, 'Name your household on a phone or Companion first. This computer then joins in.'));
    return;
  }
  if (!info.inviting) invite = null;
  const rows = [...asks, ...fs.filter(f => f.state === 'pendingOut'), ...friends];
  fill('friBody',
    info.rotate_suggested && info.can_sign ? rotateBanner() : null,
    el('div', {class: 'tiny mute', style: 'padding:4px 0 8px'}, 'Friends see you as “' + info.name + '”. ', info.can_sign ? btn('Change', () => { renaming = true; draw(); }, 'ghost') : null),
    info.error ? el('div', {class: 'small', style: 'padding:4px 0;color:var(--warn)'}, 'The friend link isn\'t running: ' + info.error) : null,
    friends.length ? el('div', {class: 'row', style: 'gap:8px;padding:6px 0 8px'},
      el('div', {class: 'grow small'}, 'Songs from friends', info.unread ? ' ' : '', info.unread ? badge(info.unread + ' new', 'acc') : null),
      btn('Open', () => openInbox(), 'ghost')) : null,
    rows.length ? rows.map(friendRow) : el('div', {class: 'small mute', style: 'padding:6px 0'}, 'No friends yet. Friends see song names and what you choose to share. Music never leaves your household.'),
    invite ? inviteBox() : adding ? addForm()
      : info.can_sign ? el('div', {class: 'row', style: 'gap:8px;padding:8px 0'},
          btn('Show invite', async () => { const r = await act('invite'); if (r && r._ok) { invite = {link: r.link, svg: r.svg}; draw(); } }, '', 'send'),
          btn('Add with a link', () => { adding = true; draw(); }, 'ghost', 'plus'))
      : el('div', {class: 'small mute', style: 'padding:6px 0'}, 'Add friends from a phone or Companion.'),
    relayRow());
}
''';
