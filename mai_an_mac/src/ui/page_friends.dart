/// Settings → Friends (`/js/friends.js`, PLAN_FRIENDS F1): this
/// household's name for friends, the invite (QR code and link), adding by
/// a link, requests to accept, and each friend with what they may see.
/// The phone's Friends page shows the same.
const uiFriendsJs = r'''
import {el, fill, badge, btn, post, get, notify, agoMs, copyText, fieldError, clock} from '/js/core.js';
import {confirmAction, confirmPrompt, openSheet} from '/js/components.js';
import {app} from '/js/state.js';
import {rpcCall, rpcCan} from '/js/rpc.js';

let rev = null, info = null, loading = false, invite = null, creating = false, adding = false, busy = false, renaming = false;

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
  ['cards', 'Send me songs and presets', 'A song they think you should hear, its name and artist, never the file; or an EQ or Punch preset of theirs.'],
  ['library', 'See my whole song list', 'Every song name in your library. Off, they see only playlists you share.'],
  ['now_playing', 'See what I\'m playing', 'The song playing here right now, while it plays.'],
  ['listen_along', 'Listen along', 'They play the same song on their own copy, in step with you.'],
  ['taste', 'See my taste', 'Your top artists and most played songs of the last year, as names and counts, so you can see how your tastes match.'],
];

/// What [f] may see, in one line.
function canSee(f) {
  const g = f.grants || {};
  const parts = [];
  if (g.library) parts.push('your whole song list'); else parts.push('only playlists you share');
  if (g.now_playing) parts.push('what you\'re playing');
  if (g.listen_along) parts.push('listening along');
  if (g.taste) parts.push('your taste');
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

function relayLabel(raw) {
  if (!raw) return 'connecting…';
  let host = raw;
  try { host = new URL(raw).hostname.toLowerCase(); } catch (_) {}
  if (host.startsWith('euc')) return 'Mai An relay (Europe)';
  if (host.startsWith('use')) return 'Mai An relay (US East)';
  if (host.startsWith('usw')) return 'Mai An relay (US West)';
  if (host.startsWith('aps')) return 'Mai An relay (Asia)';
  if (host.endsWith('.relay.n0.iroh.link')) return 'Mai An relay';
  return host;
}

function linkSummary() {
  if (!info.running) return 'Friend link: idle (starts automatically when you have friends or an active invitation).';
  const ep = info.endpoint || {};
  return (ep.online ? 'Friend link: running · ' : 'Friend link: starting · ') + relayLabel(ep.home_relay);
}

function expiryText(inv) {
  if (!inv || inv.never_expires || !inv.expires_at) return 'Until turned off';
  const left = inv.expires_at - Date.now();
  if (left <= 0) return 'Expired';
  const hours = Math.floor(left / 3600000);
  if (hours < 24) return hours <= 1 ? 'Under 1 hour left' : hours + ' hours left';
  const days = Math.ceil(left / 86400000);
  return days === 1 ? '1 day left' : days + ' days left';
}

function untilPhrase(inv) {
  if (!inv) return 'for 7 days';
  if (inv.never_expires || !inv.expires_at) return 'until you turn it off';
  return 'until ' + new Date(inv.expires_at).toLocaleDateString(undefined, {day: 'numeric', month: 'short'});
}

function usesText(inv) {
  const n = inv.uses || 0, cap = inv.cap || 3;
  if (n === 0) return 'not used yet';
  return (n === 1 ? '1 request' : n + ' requests') + ' (cap ' + cap + ')';
}

function inviteCreator() {
  const label = el('input', {type: 'text', placeholder: 'For Chris (optional)', 'aria-label': 'Invitation label', maxlength: '60', autocomplete: 'off', style: 'flex:1;min-width:180px'});
  const ttl = el('select', {'aria-label': 'Invitation lifetime'},
    el('option', {value: '1'}, '1 day'),
    el('option', {value: '7', selected: true}, '7 days (default)'),
    el('option', {value: '0'}, 'Until turned off'));
  const make = btn('Create invitation', async () => {
    const r = await act('invite', {ttl_days: Number(ttl.value), label: label.value.trim()});
    if (r && r._ok) { creating = false; invite = {link: r.link, svg: r.svg, inv: r.invite}; draw(); }
  }, '', 'send');
  label.addEventListener('keydown', e => { if (e.key === 'Enter') make.click(); });
  return el('div', {style: 'margin:8px 0;padding:10px;border:1px solid var(--line);border-radius:10px'},
    el('div', {class: 't', style: 'padding-bottom:6px'}, 'Invite someone'),
    el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, label, ttl, make, btn('Cancel', () => { creating = false; draw(); }, 'ghost')),
    el('div', {class: 'tiny mute', style: 'padding-top:6px'}, 'One person per link (up to 3 requests). This computer answers while your phone sleeps, and you can turn it off anytime.'));
}

function inviteBox() {
  const box = el('div', {class: 'qrbox'});
  if (invite.svg) box.innerHTML = invite.svg;
  const inv = invite.inv || {};
  const title = inv.label ? 'Invitation · ' + inv.label : 'Invitation ready';
  return el('div', {class: 'qrpair', style: 'margin:8px 0'}, invite.svg ? box : null, el('div', {class: 'grow'},
    el('div', {class: 't'}, title),
    el('div', {class: 'small mute'}, 'Works ' + untilPhrase(inv) + ', for one person (up to ' + (inv.cap || 3) + ' requests). This computer answers while your phone sleeps.'),
    el('div', {class: 'btns', style: 'margin-top:10px'},
      btn('Copy link', () => copyText(invite.link, 'Invite link copied'), 'ghost', 'copy'),
      inv.id ? btn('New link', async () => {
        const r = await act('invite/regenerate', {id: inv.id});
        if (r && r._ok) { invite = {link: r.link, svg: r.svg, inv: r.invite}; notify('Previous link turned off; new link ready'); draw(); }
      }, 'ghost', 'refresh') : null,
      inv.id ? btn('Turn off', async () => {
        await act('invite/revoke', {id: inv.id}, () => { invite = null; notify('Invitation turned off'); });
      }, 'ghost') : null,
      btn('Hide', () => { invite = null; draw(); }, 'ghost'))));
}

function invitesBlock() {
  const active = (info.invites || []).filter(i => i.active);
  if (!active.length) return null;
  return el('div', {style: 'padding:8px 0'},
    el('div', {class: 'small', style: 'font-weight:600;padding-bottom:4px'}, 'Active invitations'),
    ...active.map(inv => el('div', {class: 'row', style: 'gap:8px;padding:6px 0;border-bottom:1px solid var(--line)'},
      el('div', {class: 'grow'},
        el('div', {class: 'small'}, inv.label || 'Friend invitation'),
        el('div', {class: 'tiny mute'}, expiryText(inv) + ' · ' + usesText(inv))),
      inv.link ? btn('Copy', () => copyText(inv.link, 'Invite link copied'), 'ghost', 'copy') : null,
      btn('New link', async () => {
        const r = await act('invite/regenerate', {id: inv.id});
        if (r && r._ok) { invite = {link: r.link, svg: r.svg, inv: r.invite}; notify('Previous link turned off; new link ready'); draw(); }
      }, 'ghost'),
      btn('Turn off', () => act('invite/revoke', {id: inv.id}, () => {
        if (invite && invite.inv && invite.inv.id === inv.id) invite = null;
        notify('Invitation turned off');
      }), 'ghost'))));
}

function addForm() {
  const input = el('input', {type: 'text', placeholder: 'maian://friend?…', 'aria-label': 'Invite link', autocomplete: 'off', spellcheck: 'false', style: 'flex:1;min-width:220px'});
  let row;
  const go = btn('Add', async () => {
    if (!input.value.trim()) { fieldError([input], 'Paste the link they sent', row); return; }
    go.disabled = true;
    await act('add', {link: input.value}, r => {
      adding = false;
      const who = r.added || 'them';
      if (r.mutual) notify('You and ' + who + ' are friends!');
      else if (r.delivered === false) notify('Request saved. ' + who + '\'s Mai An isn\'t reachable right now; we\'ll deliver it automatically.');
      else notify('Request delivered to ' + who + '. Waiting for them to accept.');
    });
    go.disabled = false;
  }, '', 'plus');
  input.addEventListener('keydown', e => { if (e.key === 'Enter') go.click(); });
  row = el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, input, go, btn('Cancel', () => { adding = false; draw(); }, 'ghost'));
  return el('div', {style: 'padding:8px 0'},
    el('div', {class: 'small mute', style: 'padding-bottom:8px'}, 'Paste the invite link a friend copied from their Friends page.'),
    row);
}

/// Add friend from anywhere (PLAN_5.3_HUB_POLISH H3): the invite (QR and
/// link) and a box for their link, in a sheet. Before the household has a
/// name, the Friends page instead.
export async function openAddFriend(goFriends) {
  if (!info) { try { info = await get('/api/friends'); } catch (_) { /* below */ } }
  if (!info || info.available === false || info.starting || !info.name || !info.can_sign) { goFriends(); return; }
  const r = await act('invite');
  if (!r || !r._ok) return;
  const box = el('div', {class: 'qrbox'});
  if (r.svg) box.innerHTML = r.svg;
  const input = el('input', {type: 'text', placeholder: 'maian://friend?…', 'aria-label': 'Their invite link', autocomplete: 'off', spellcheck: 'false', style: 'flex:1;min-width:200px'});
  let sh = null, row;
  const add = btn('Add', async () => {
    if (!input.value.trim()) { fieldError([input], 'Paste the link they sent', row); return; }
    add.disabled = true;
    await act('add', {link: input.value}, x => {
      const who = x.added || 'them';
      if (x.mutual) notify('You and ' + who + ' are friends!');
      else if (x.delivered === false) notify('Request saved. ' + who + '\'s Mai An isn\'t reachable right now; we\'ll deliver it automatically.');
      else notify('Request delivered to ' + who + '. Waiting for them to accept.');
      if (sh) sh.close();
    });
    add.disabled = false;
  }, '', 'plus');
  input.addEventListener('keydown', e => { if (e.key === 'Enter') add.click(); });
  row = el('div', {class: 'row', style: 'gap:8px;flex-wrap:wrap'}, input, add);
  sh = openSheet({
    title: 'Add a friend',
    subtitle: 'Friends see you as “' + info.name + '”. Song names only: music never leaves your household.',
    body: [
      el('div', {class: 'qrpair', style: 'margin:4px 0 14px'}, r.svg ? box : null, el('div', {class: 'grow'},
        el('div', {class: 't'}, 'Show this to a friend'),
        el('div', {class: 'small mute'}, 'In Mai An on their phone: Friends → Scan, or tap the link. Works for 7 days, for one person, while this computer is on. Manage or turn it off in Settings → Friends.'),
        el('div', {class: 'btns', style: 'margin-top:10px'}, btn('Copy link', () => copyText(r.link, 'Invite link copied'), 'ghost', 'copy')))),
      el('div', {class: 'small mute', style: 'padding-bottom:8px'}, 'Or paste the invite link they sent you:'),
      row,
    ],
  });
  setTimeout(() => input.focus(), 50);
}

function seen(f) {
  if (f.state === 'pendingOut') {
    const ask = f.ask || {};
    if (f.pending_status === 'failed') {
      const r = ask.failed || 'not_open';
      if (r === 'expired') return 'This invitation expired. Ask them for a new one.';
      if (r === 'revoked') return 'They turned this invitation off. Ask them for a new one.';
      if (r === 'used') return 'This invitation has already been used. Ask them for a new one.';
      return 'This invite has run out or was closed. Ask them for a new one.';
    }
    if (f.pending_status === 'waiting_peer') {
      const when = ask.last ? ' (tried ' + agoMs(ask.last) + ')' : '';
      return ask.last_error === 'unknown_token'
        ? 'Their devices are still catching up' + when
        : 'Request not delivered yet' + when + ' · retrying automatically';
    }
    return 'Request delivered · waiting for them to accept';
  }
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
    actions = [btn('Accept', () => act('accept', {identity: f.identity}, r => notify(
        r.delivered === false
          ? 'You\'re friends. ' + f.name + ' will see it next time their Mai An is reachable.'
          : 'You and ' + f.name + ' are friends'))),
      btn('Decline', () => act('decline', {identity: f.identity}), 'ghost')];
  } else if (f.state === 'pendingOut') {
    const isFailed = f.pending_status === 'failed';
    const isWaitingPeer = f.pending_status === 'waiting_peer';
    actions = [
      isWaitingPeer ? btn('Check now', () => act('retry', {identity: f.identity}), 'ghost') : null,
      btn(isFailed ? 'Dismiss' : 'Cancel request', () => act('cancel', {identity: f.identity}, () => notify(isFailed ? 'Removed' : 'Request cancelled')), 'ghost'),
    ];
  } else {
    actions = [btn('Details', () => details(f), 'ghost')];
  }
  const sub = f.state === 'pendingIn'
    ? seen(f) + (f.via_label ? ' · via “' + f.via_label + '”' : '')
    : seen(f) + (f.state === 'friend' ? ' · sees ' + canSee(f) : '');
  return el('div', {class: 'row', style: 'gap:8px;padding:8px 0'},
    el('div', {class: 'grow'},
      el('div', {}, title, ' ', f.state === 'pendingIn' ? badge('Request', 'warn') : null),
      el('div', {class: 'tiny mute'}, sub),
      f.state === 'pendingIn' && f.via_uses > 1 ? el('div', {class: 'tiny', style: 'color:var(--warn)'}, 'More than one household used this link — check who sent it.') : null,
      f.state === 'pendingIn' && f.safety_code ? el('div', {class: 'tiny mute'}, 'Safety code: ' + f.safety_code + ' (optional check)') : null),
    ...actions);
}

function dialLine(d) {
  const role = d.role === 'companion' ? 'Computer' : d.role === 'server' ? 'Server' : 'Phone';
  const dial = d.last_dial;
  if (!dial) return role + ' · not tried yet';
  const when = dial.at ? agoMs(dial.at) + ': ' : '';
  const what = dial.result === 'ok' ? 'answered'
    : dial.result === 'timeout' ? 'no answer (closed or asleep)'
    : dial.result === 'refused' ? 'refused'
    : dial.result === 'no_address' ? 'address not found yet' : 'connection closed';
  return role + ' · ' + when + what;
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
  const devs = f.roster_devices || [];
  const sheet = openSheet({
    title: f.name,
    subtitle: f.household && f.household !== f.name ? 'Their household calls itself ' + f.household : 'Friends since ' + new Date(f.added_at).toLocaleDateString(),
    body: el('div', {},
      el('div', {class: 'small', style: 'font-weight:600;padding-bottom:4px'}, 'Name'),
      name,
      f.safety_code ? el('div', {style: 'margin-top:14px;padding:10px;border:1px solid var(--line);border-radius:10px'},
        el('div', {class: 'tiny mute'}, 'Safety code (optional check)'),
        el('div', {class: 'small', style: 'font-weight:600;padding:2px 0;user-select:all'}, f.safety_code),
        el('div', {class: 'tiny mute'}, 'If you want to be sure, check these six words match on ' + f.name + '\'s Mai An.')) : null,
      el('div', {style: 'margin-top:14px;padding:10px;border:1px solid var(--line);border-radius:10px'},
        el('div', {class: 'tiny mute', style: 'padding-bottom:4px'}, 'Connection'),
        el('div', {class: 'small'}, linkSummary()),
        ...devs.map(d => el('div', {class: 'tiny mute'}, dialLine(d)))),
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
    app.searchOnline([song.artist, song.title].filter(Boolean).join(' '), 'soulseek');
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

// ── Shared playlists (F3) ──

const empty = text => el('div', {class: 'small mute', style: 'padding:10px 0'}, text);
const line = 'gap:10px;padding:8px 0;border-bottom:1px solid var(--line)';

/// Share playlist [id] with friends: who, and whether they may edit.
export async function sharePlaylist(id, name) {
  const r = await post('/api/friends/share/get', {playlist: id});
  if (!r._ok) return;
  const fs = r.friends || [];
  if (!fs.length) { notify('Add a friend first: Settings → Friends', {kind: 'problem'}); return; }
  const picks = fs.map(f => {
    const on = el('input', {type: 'checkbox'});
    on.checked = !!f.shared;
    const ed = el('input', {type: 'checkbox'});
    ed.checked = !!f.editable;
    ed.disabled = !!r.smart;
    const sub = !f.can ? 'Their app can\'t take shared playlists yet: it goes once they update'
      : f.shared ? (f.sent ? 'Shared' : 'Goes when they\'re online') : 'Not shared';
    return [f, on, ed, el('div', {class: 'row', style: line},
      el('div', {class: 'grow'}, el('div', {}, f.name), el('div', {class: 'tiny mute'}, sub)),
      r.smart ? null : el('label', {class: 'row small', style: 'gap:6px;cursor:pointer'}, ed, 'Can edit'),
      el('label', {class: 'switch', title: 'Share with ' + f.name}, on, el('span', {})))];
  });
  const sheet = openSheet({
    title: 'Share with friends',
    subtitle: '“' + name + '”',
    body: el('div', {},
      ...picks.map(p => p[3]),
      el('div', {class: 'tiny mute', style: 'padding-top:10px'},
        r.smart
          ? 'A smart playlist goes as its rule (' + (r.rule || 'smart') + ') with the songs it holds now. Friends can\'t edit it.'
          : 'Friends get the song names and play them from their own library. With Can edit, they may add, remove and reorder songs and rename it. They never change who it\'s shared with.',
        ' Stop sharing and they keep a copy marked No longer shared.')),
    actions: [
      btn('Cancel', () => sheet.close(), 'ghost'),
      btn('Save', async () => {
        const friends = picks.filter(p => p[1].checked).map(p => ({identity: p[0].identity, editable: p[2].checked}));
        const res = await post('/api/friends/share/set', {playlist: id, friends});
        if (!res._ok) return;
        sheet.close();
        notify(friends.length ? 'Shared with ' + friends.length + (friends.length === 1 ? ' friend' : ' friends') : 'No longer shared');
      }, '', 'send'),
    ],
  });
}

/// A song from this library onto a playlist a friend lets you edit.
export async function addToShared(ref, what) {
  const r = await post('/api/friends/shared', {});
  if (!r._ok) return;
  const mine = (r.incoming || []).filter(c => c.editable && c.state === 'shared');
  if (!mine.length) { notify('No friend has shared a playlist you can edit', {kind: 'problem'}); return; }
  const sheet = openSheet({
    title: 'Add to a friend\'s playlist',
    subtitle: what,
    body: el('div', {}, ...mine.map(c => el('div', {class: 'row', style: line},
      el('div', {class: 'grow'}, el('div', {}, c.title), el('div', {class: 'tiny mute'}, c.from + ' · ' + c.count + (c.count === 1 ? ' song' : ' songs'))),
      btn('Add', async () => {
        const res = await post('/api/friends/shared/edit', {key: c.key, change: {op: 'add', ref}});
        if (!res._ok) return;
        sheet.close();
        notify('Added to “' + c.title + '”');
      }, '', 'plus')))),
    actions: [btn('Cancel', () => sheet.close(), 'ghost')],
  });
}

function copyRow(c, sheet) {
  const tags = [
    c.state === 'ended' ? badge('No longer shared', 'dev') : null,
    c.editable && c.state === 'shared' ? badge('You can edit', 'blue') : null,
    c.new && c.state === 'shared' ? badge('New', 'acc') : null,
  ];
  return el('div', {class: 'row', style: line},
    el('div', {class: 'grow'},
      el('div', {style: c.new ? 'font-weight:600' : ''}, c.title, ' ', ...tags),
      el('div', {class: 'tiny mute'}, 'From ' + c.from + ' · ' + c.count + (c.count === 1 ? ' song' : ' songs') + (c.rule ? ' · ' + c.rule : ''))),
    btn('Open', () => openCopy(c.key, () => sheet.reload()), '', 'list'));
}

function ownRow(o, sheet) {
  return el('div', {class: 'row', style: line},
    el('div', {class: 'grow'},
      el('div', {}, o.title),
      el('div', {class: 'tiny mute'}, 'With ' + o.with.map(w => w.name + (w.editable ? ' (can edit)' : '')).join(', '))),
    btn('Change', async () => { await sharePlaylist(o.id, o.title); setTimeout(() => sheet.reload(), 600); }, 'ghost'));
}

/// Taste (F6): how each friend's listening matches yours, the circle's
/// shared favourites, and a walk from a friend's most played songs.
export async function openTaste() {
  const sheet = openSheet({title: 'Taste', subtitle: 'From the last year of listening: names and counts only.', body: el('div', {class: 'small mute'}, 'Asking your friends…'), width: '640px'});
  const head = t => el('div', {style: 'font-weight:600;padding:12px 0 4px'}, t);
  sheet.reload = async refresh => {
    let r;
    try { r = await post('/api/friends/taste', {refresh: !!refresh}); } catch (_) { return; }
    if (!r._ok) return;
    r = r.taste || {};
    const you = r.you || [], circle = r.circle || [];
    const body = [];
    if (circle.length) {
      body.push(head('Your circle'), el('div', {class: 'tiny mute'}, 'Artists played across you and the friends who share their taste.'));
      body.push(...circle.map(c => el('div', {class: 'row', style: line},
        el('div', {class: 'grow'}, c.name), el('div', {class: 'tiny mute'}, c.people > 1 ? c.who.join(', ') : c.who[0]))));
    }
    for (const f of r.friends || []) body.push(...tasteFriend(f, sheet));
    body.push(head('You'), you.length
      ? el('div', {class: 'small'}, you.map(a => a.name).join(' · '))
      : empty('Play some music and your top artists show here.'));
    sheet.setBody(body);
    sheet.setActions([btn('Ask again', () => sheet.reload(true), 'ghost'), btn('Done', () => sheet.close())]);
  };
  sheet.reload(false);
}

function tasteFriend(f, sheet) {
  const out = [el('div', {style: 'font-weight:600;padding:12px 0 4px'}, f.name,
    f.match != null ? ' ' : '', f.match != null ? badge(f.match + '% match', 'acc') : null)];
  const say = {
    not_shared: f.name + ' doesn\'t share their taste with you.',
    old: f.name + '\'s Mai An is too old for Taste.',
    offline: 'Couldn\'t reach ' + f.name + ' just now.',
    error: 'Something went wrong asking ' + f.name + '.',
    waiting: 'Not asked yet.',
  }[f.state];
  if (say && f.state !== 'ok' && f.top == null) { out.push(empty(say)); return out; }
  if (f.state === 'offline') out.push(el('div', {class: 'tiny mute'}, 'Couldn\'t reach them just now: this is from ' + agoMs(f.at) + '.'));
  if ((f.artists || []).length) out.push(el('div', {class: 'small'}, 'You both play: ' + f.artists.join(', ')));
  if (f.of) out.push(el('div', {class: 'tiny mute'}, 'You have ' + f.common + ' of ' + (f.whole_list ? 'their ' + f.of + ' songs' : 'the ' + f.of + ' songs they played this year') + '.'));
  const top = f.top || [];
  const refs = top.filter(t => t.song_uid).map(t => 'song:' + t.song_uid);
  if (top.length) {
    out.push(el('div', {class: 'row', style: 'gap:8px;padding:6px 0'},
      el('div', {class: 'grow tiny mute'}, 'Their most played'),
      refs.length ? btn('Walk their taste', async () => {
        const r = await post('/api/friends/taste/walk', {identity: f.identity});
        if (!r._ok) return;
        app.playPaths(r.songs.map(u => 'song:' + u), 0, f.name + '\'s taste');
        sheet.close();
      }, '', 'play') : null));
    out.push(...top.slice(0, 10).map(t => {
      const ref = t.song_uid ? 'song:' + t.song_uid : null;
      return el('div', {class: 'row', style: line + (ref ? '' : ';opacity:.75')},
        el('div', {class: 'grow'}, t.title, t.artist ? ' · ' + t.artist : '', ' ', ref ? null : badge('Not in your library', 'dev')),
        ref ? btn('Play', () => app.playPaths([ref], 0, '“' + t.title + '”'), 'ghost', 'play')
          : btn('Find this', () => { sheet.close(); app.searchOnline([t.artist, t.title].filter(Boolean).join(' '), 'soulseek'); }, 'ghost', 'search'));
    }));
  }
  return out;
}

/// Presets (F7): EQ and Punch presets friends sent, saved or used on the
/// phone (whose sound settings these are), and sending yours.
const kindName = k => k === 'eq' ? 'EQ' : 'Punch';

/// The phone's presets that can be sent, as core's sendablePresets.
function sendable(dsp) {
  const out = [];
  const eq = dsp.eq || {};
  for (const [name, gains] of Object.entries(eq.customPresets || {})) out.push({kind: 'eq', name, gains});
  if (eq.activePreset === 'Custom' && eq.gains) out.push({kind: 'eq', name: 'My EQ', gains: eq.gains});
  if (dsp.punch) out.push({kind: 'punch', name: dsp.punch.preset && dsp.punch.preset !== 'Custom' ? dsp.punch.preset : 'My Punch', punch: dsp.punch});
  return out;
}

export async function openPresets() {
  let tab = 'in';
  const sheet = openSheet({title: 'Presets', subtitle: 'EQ and Punch presets: names and numbers, made by you and your friends.', body: el('div', {class: 'small mute'}, 'Loading…'), width: '600px'});
  const phone = () => rpcCan(app.S, 'dsp.preset');
  const use = async p => {
    if (!phone()) { notify('Connect your phone first: presets are its sound settings', {kind: 'problem'}); return; }
    const eq = p.kind === 'eq';
    if (!eq && !await confirmPrompt({title: 'Use ' + p.from + '\'s Punch settings?', message: 'They replace your Punch settings on the phone. Punch stays on or off as it is.', confirm: 'Use them'})) return;
    try {
      if (eq) await rpcCall('dsp.preset', {target: 'eq', action: 'save', name: p.name, gains: p.gains}, {timeoutMs: 8000});
      else await rpcCall('dsp.set', {punch: {...p.punch, preset: 'Custom'}}, {timeoutMs: 8000});
      notify(eq ? 'Saved to your EQ presets: “' + p.name + '”' : 'Punch settings used');
      await post('/api/friends/presets/read', {key: p.key});
      sheet.reload();
    } catch (e) { notify(e.message || 'Couldn\'t use it', {kind: 'problem'}); }
  };
  const received = p => el('div', {style: line + ';flex-direction:column;align-items:stretch'},
    el('div', {style: p.read ? '' : 'font-weight:600'}, p.name + ' · ' + kindName(p.kind)),
    el('div', {class: 'tiny mute'}, 'From ' + p.from + ' · ' + agoMs(p.at)),
    p.note ? el('div', {class: 'small'}, '“' + p.note + '”') : null,
    el('div', {class: 'row', style: 'gap:6px;padding-top:4px'},
      btn(p.kind === 'eq' ? 'Save to my EQ' : 'Use these settings', () => use(p), 'ghost', p.kind === 'eq' ? 'save' : null),
      btn('Delete', async () => { await post('/api/friends/presets/delete', {key: p.key}); sheet.reload(); }, 'ghost')));
  const sentRow = p => el('div', {class: 'row', style: line},
    el('div', {class: 'grow'}, p.name + ' · ' + kindName(p.kind)),
    el('div', {class: 'tiny mute'}, 'To ' + p.to + ' · ' + agoMs(p.at) + ' · ' + ({delivered: 'delivered', refused: 'they don\'t take presets'}[p.state] || 'goes when they\'re online')));
  sheet.reload = async () => {
    let r;
    try { r = await post('/api/friends/presets', {}); } catch (_) { return; }
    if (!r._ok) return;
    const inc = r.inbox || [], out = r.sent || [];
    const tabs = el('div', {class: 'row', style: 'gap:6px;padding-bottom:8px'},
      btn('Received' + (inc.length ? ' (' + inc.length + ')' : ''), () => { tab = 'in'; sheet.reload(); }, tab === 'in' ? 'chip on' : 'chip'),
      btn('Sent' + (out.length ? ' (' + out.length + ')' : ''), () => { tab = 'out'; sheet.reload(); }, tab === 'out' ? 'chip on' : 'chip'));
    const list = tab === 'in'
      ? (inc.length ? inc.map(received) : [empty('Nothing yet. When a friend sends you a preset, it shows here.')])
      : (out.length ? out.map(sentRow) : [empty('Nothing sent yet.')]);
    sheet.setBody([tabs, ...list, phone() ? null : el('div', {class: 'tiny mute', style: 'padding-top:8px'}, 'Presets are the phone\'s sound settings: connect it to save or send one.')]);
    sheet.setActions([btn('Send one of yours', () => sendPreset(sheet), 'ghost', 'send'), btn('Done', () => sheet.close())]);
  };
  sheet.reload();
}

async function sendPreset(parent) {
  if (!rpcCan(app.S, 'dsp.state')) { notify('Connect your phone first: presets are its sound settings', {kind: 'problem'}); return; }
  const to = ((info && info.friends) || []).filter(f => f.state === 'friend' && f.presets !== false && (f.grants || {}).cards !== false);
  if (!to.length) { notify('Add a friend first', {kind: 'problem'}); return; }
  let mine;
  try { mine = sendable(await rpcCall('dsp.state', {}, {timeoutMs: 8000})); } catch (e) { notify(e.message || 'Couldn\'t read the phone\'s presets', {kind: 'problem'}); return; }
  if (!mine.length) { notify('Save an EQ preset first', {kind: 'problem'}); return; }
  let which = 0;
  const picked = new Set(to.length === 1 ? [to[0].identity] : []);
  const note = el('input', {type: 'text', maxlength: '500', placeholder: 'A note (optional)', style: 'width:100%'});
  const sheet = openSheet({title: 'Send a preset', body: el('div', {}), width: '480px'});
  const draw = () => {
    sheet.setBody([
      ...mine.map((p, i) => el('label', {class: 'row', style: 'gap:8px;padding:4px 0'},
        el('input', {type: 'radio', name: 'presetPick', checked: i === which ? true : null, onchange: () => { which = i; }}),
        el('div', {class: 'grow'}, p.name, ' ', badge(kindName(p.kind), 'dev')))),
      el('div', {class: 'tiny mute', style: 'padding:10px 0 4px'}, 'To'),
      ...to.map(f => el('label', {class: 'row', style: 'gap:8px;padding:4px 0'},
        el('input', {type: 'checkbox', checked: picked.has(f.identity) ? true : null, onchange: e => { e.target.checked ? picked.add(f.identity) : picked.delete(f.identity); }}),
        el('div', {class: 'grow'}, f.name))),
      note,
      el('div', {class: 'tiny mute', style: 'padding-top:6px'}, 'They get its name and numbers, to save or try on their own player.'),
    ]);
    sheet.setActions([btn('Cancel', () => sheet.close(), 'ghost'), btn('Send', async () => {
      if (!picked.size) { notify('Pick a friend', {kind: 'problem'}); return; }
      const r = await post('/api/friends/presets/send', {to: [...picked], preset: {...mine[which], note: note.value}});
      if (!r._ok) return;
      sheet.close();
      notify(r.held ? 'Sent. It goes to the others when they\'re online.' : 'Sent');
      parent.reload();
    }, '', 'send')]);
  };
  draw();
}

/// Playlists friends shared here, and this household's shared ones.
export async function openShared() {
  let tab = 'in';
  const sheet = openSheet({title: 'Shared playlists', subtitle: 'Songs play from your own library. Not there? Find them in Search.', body: el('div', {class: 'small mute'}, 'Loading…'), width: '640px'});
  sheet.reload = async () => {
    let r;
    try { r = await post('/api/friends/shared', {}); } catch (_) { return; }
    if (!r._ok) return;
    const inc = r.incoming || [], out = r.outgoing || [];
    const tabs = el('div', {class: 'row', style: 'gap:6px;padding-bottom:8px'},
      btn('From friends' + (inc.length ? ' (' + inc.length + ')' : ''), () => { tab = 'in'; sheet.reload(); }, tab === 'in' ? 'chip on' : 'chip'),
      btn('Yours' + (out.length ? ' (' + out.length + ')' : ''), () => { tab = 'out'; sheet.reload(); }, tab === 'out' ? 'chip on' : 'chip'));
    const list = tab === 'in'
      ? (inc.length ? inc.map(c => copyRow(c, sheet)) : [empty('Nothing yet. When a friend shares a playlist with you, it shows here.')])
      : (out.length ? out.map(o => ownRow(o, sheet)) : [empty('Share one of your playlists from its menu: Share with friends.')]);
    sheet.setBody([tabs, ...list]);
    sheet.setActions([btn('Done', () => sheet.close())]);
  };
  sheet.reload();
}

/// One playlist a friend shared: each song matched against this library.
async function openCopy(key, changed) {
  const sheet = openSheet({title: 'Shared playlist', body: el('div', {class: 'small mute'}, 'Loading…'), width: '640px'});
  let p = null;
  const edit = async change => {
    const r = await post('/api/friends/shared/edit', {key, change});
    if (r._ok) { p = r; draw(); }
  };
  const draw = () => {
    const rows = p.rows || [];
    const refs = rows.filter(x => x.match && x.match.song).map(x => 'song:' + x.match.song);
    const ed = !!p.editable;
    const title = ed
      ? el('div', {class: 'pl-name', contenteditable: 'plaintext-only', spellcheck: 'false', title: 'Click to rename'}, p.title)
      : el('div', {class: 'pl-name'}, p.title);
    if (ed) {
      title.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); title.blur(); } });
      title.addEventListener('blur', () => { const n = title.textContent.trim(); if (n && n !== p.title) edit({op: 'title', title: n}); else title.textContent = p.title; });
    }
    const head = el('div', {style: 'padding-bottom:8px'}, title,
      el('div', {class: 'small mute'}, 'From ' + p.from + ' · ' + rows.length + (rows.length === 1 ? ' song' : ' songs') + ' · ' + refs.length + ' in your library'),
      p.rule ? el('div', {class: 'small'}, 'Smart: ' + p.rule) : null,
      p.state === 'ended' ? el('div', {class: 'small', style: 'padding-top:4px'}, badge('No longer shared', 'dev'), ' ', p.from + ' stopped sharing it. Keep it as your own playlist or delete it.') : null,
      p.cut ? el('div', {class: 'tiny mute'}, 'Only the first ' + rows.length + ' songs came.') : null);
    const list = rows.map((x, i) => {
      const m = x.match || {}, ref = m.song ? 'song:' + m.song : null;
      const tag = !ref ? badge('Not in your library', 'dev') : m.confidence === 'probable' ? badge('Probably', 'warn') : null;
      return el('div', {class: 'row', style: line + (ref ? '' : ';opacity:.75')},
        el('div', {class: 'grow'}, el('div', {}, x.title, x.artist ? ' · ' + x.artist : '', ' ', tag), x.album ? el('div', {class: 'tiny mute'}, x.album) : null),
        ref ? btn('Play', () => { app.playPaths(refs, refs.indexOf(ref), '“' + p.title + '”'); }, '', 'play')
          : btn('Find this', () => { sheet.close(); app.searchOnline([x.artist, x.title].filter(Boolean).join(' '), 'soulseek'); }, 'ghost', 'search'),
        ed && i > 0 ? btn('', () => edit({op: 'move', id: x.id, to: i - 1}), 'icon', 'up') : null,
        ed && i < rows.length - 1 ? btn('', () => edit({op: 'move', id: x.id, to: i + 1}), 'icon', 'down') : null,
        ed ? btn('', () => edit({op: 'remove', id: x.id}), 'icon', 'x') : null);
    });
    sheet.setBody([head, ...(list.length ? list : [empty('No songs on it yet.')]),
      ed ? el('div', {class: 'tiny mute', style: 'padding-top:8px'}, 'Add songs from the Library: a song\'s menu → Add to a friend\'s playlist. Your changes go to ' + p.from + ', whose copy is the one everyone sees.') : null]);
    sheet.setActions([
      btn('Delete', async () => {
        const ok = await confirmAction('friends.shared_delete', {
          vars: {name: p.title},
          fallback: p.state === 'ended'
            ? {title: 'Delete this copy?', message: 'Delete “' + p.title + '”? Your own playlists stay as they are.', confirm: 'Delete', cancel: 'Cancel', danger: true}
            : {title: 'Remove this shared playlist?', message: 'Remove “' + p.title + '” from here? ' + p.from + ' still shares it; it comes back only if they share it again.', confirm: 'Remove', cancel: 'Cancel', danger: true},
        });
        if (!ok) return;
        const r = await post('/api/friends/shared/delete', {key});
        if (r._ok) { sheet.close(); changed && changed(); }
      }, 'ghost', 'trash'),
      p.rule ? btn('Save the rule', () => save(true), 'ghost', 'spark') : null,
      btn('Save as my playlist', () => save(false), '', 'addpl'),
      refs.length ? btn('Play', () => app.playPaths(refs, 0, '“' + p.title + '”'), '', 'play') : null,
    ]);
  };
  const save = async asRule => {
    const r = await post('/api/friends/shared/save', {key, as_rule: asRule});
    if (!r._ok) return;
    notify(asRule ? 'Saved the rule as your own playlist' : 'Saved as your own playlist. Songs not in your library show greyed, with Find this.');
    if (p.state === 'ended') { sheet.close(); changed && changed(); }
  };
  const r = await post('/api/friends/shared/open', {key});
  if (!r._ok) { sheet.close(); return; }
  p = r;
  draw();
  changed && changed();
}

// ── Notifications (Together T5) ──

const NOTICES = [
  ['message', 'Messages'],
  ['song', 'Songs sent to you'],
  ['listen', 'Friends starting to play'],
  ['playlist', 'Shared playlists'],
  ['request', 'Friend requests'],
];

function noticesBlock() {
  const n = info.notify || {}, off = new Set(n.off || []), muted = (n.muted || []).length;
  return el('div', {style: 'padding:6px 0'},
    el('div', {class: 'small', style: 'font-weight:600;padding-bottom:4px'}, 'Notifications'),
    ...NOTICES.map(([k, t]) => {
      const on = el('input', {type: 'checkbox'});
      on.checked = !off.has(k);
      on.addEventListener('change', () => act('notify/kind', {kind: k, on: on.checked}));
      return el('label', {class: 'opt', style: 'cursor:pointer'}, el('div', {}, el('div', {class: 't'}, t)), el('span', {class: 'switch'}, on, el('span', {})));
    }),
    el('div', {class: 'tiny mute', style: 'padding-top:4px'}, 'For the whole household. The phone tells you first; this computer tells you while no phone is in touch.' +
      (muted ? ' ' + muted + (muted === 1 ? ' friend is' : ' friends are') + ' muted: unmute in their chat in the Hub.' : '')));
}

function draw() {
  if (!info) return;
  const fs = info.friends || [];
  const friends = fs.filter(f => f.state === 'friend');
  const asks = fs.filter(f => f.state === 'pendingIn');
  fill('friRight', asks.length ? badge(asks.length === 1 ? '1 request' : asks.length + ' requests', 'warn')
    : info.chat_unread ? badge(info.chat_unread + ' new', 'acc')
    : friends.length ? badge(friends.length === 1 ? '1 friend' : friends.length + ' friends', 'ok') : null);
  if (info.available === false) {
    fill('friBody', el('div', {class: 'small mute', style: 'padding:6px 0'}, 'Friends can\'t run on this computer: its link library is missing.'));
    return;
  }
  if (info.starting) {
    fill('friBody', el('div', {class: 'small mute', style: 'padding:6px 0'}, 'Friends are starting…'));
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
    el('div', {class: 'tiny mute', style: 'padding:4px 0 4px'}, 'Friends see you as “' + info.name + '”. ', info.can_sign ? btn('Change', () => { renaming = true; draw(); }, 'ghost') : null),
    el('div', {class: 'tiny mute', style: 'padding-bottom:6px'}, linkSummary()),
    info.error ? el('div', {class: 'small', style: 'padding:4px 0;color:var(--warn)'}, 'The friend link isn\'t running: ' + info.error) : null,
    rows.length ? rows.map(friendRow) : el('div', {class: 'small mute', style: 'padding:6px 0'}, 'No friends yet. Friends see song names and what you choose to share. Music never leaves your household.'),
    invite ? inviteBox() : creating ? inviteCreator() : adding ? addForm()
      : info.can_sign ? el('div', {class: 'row', style: 'gap:8px;padding:8px 0'},
          btn('Invite someone', () => { creating = true; draw(); }, '', 'send'),
          btn('Add with a link', () => { adding = true; draw(); }, 'ghost', 'plus'))
      : el('div', {class: 'small mute', style: 'padding:6px 0'}, 'Add friends from a phone or Companion.'),
    invitesBlock(),
    friends.length ? noticesBlock() : null,
    relayRow());
}
''';
