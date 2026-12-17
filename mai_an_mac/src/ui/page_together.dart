/// The Hub (`/js/pages/together.js`, PLAN_5.3 T6; was Together): friends' chats, who is
/// playing now and listening along, requests, Jarvis pinned, and the ways
/// into Friends, Party and Network. The phone's Hub tab shows the same.
///
/// Safe side (5.3): plain text and song cards only. Links open only when
/// core's chatSpans marks them (never download links), nothing is fetched
/// to preview them, and a song not in this library only opens Search.
const uiPageTogetherJs = r'''
import {$, el, fill, badge, btn, post, get, notify, agoMs, hhmm, clock, go, icon} from '/js/core.js';
import {openSheet} from '/js/components.js';
import {app} from '/js/state.js';
import {openInbox, openShared, openTaste, openPresets, renderFriends} from '/js/friends.js';
import {renderParty} from '/js/party.js';
import {drawGraph} from '/js/netgraph.js';

let rev = null, info = null, chats = [], loading = false, again = false;
let open = '', thread = [], busy = false;
let composer = null, sendBtn = null;

/// Called with every state: fetches again when friends changed, or a
/// different chat was opened (`#hub/<identity>`).
export function renderTogether(s) {
  wireBack();
  const sub = app.sub || '';
  const view = sub === 'friends' || sub === 'party' ? sub : sub === '' ? 'home' : 'chats';
  if ($('hubChats')) {
    $('hubHome').hidden = view !== 'home';
    $('hubChats').hidden = view !== 'chats';
    $('hubFriends').hidden = view !== 'friends';
    $('hubParty').hidden = view !== 'party';
    $('hubBack').hidden = view === 'home';
    $('hubSub').textContent = VIEW_SUB[view];
    if ($('pageTitle')) $('pageTitle').textContent = VIEW_TITLE[view];
  }
  if (view === 'friends') return renderFriends(s);
  if (view === 'party') return renderParty(s);
  if (view === 'home') pullNet();
  const want = sub === 'messages' ? '' : sub;
  const r = (s.friends || {}).rev;
  if (want !== open) { open = want; thread = []; load(r); return; }
  if (r !== rev) load(r);
  else if (!info) draw();
}

const VIEW_TITLE = {home: 'Hub', chats: 'Messages', friends: 'Friends', party: 'Party'};
const VIEW_SUB = {
  home: 'Your household\'s devices, what friends are playing, and the ways into Friends, Messages and Party. Song names only: music never leaves your household.',
  chats: 'Chats with friends and Jarvis. Plain text and songs as their names: each of you plays your own copy.',
  friends: 'Your household\'s name, invites, requests, and what each friend may see.',
  party: 'Guests in the room add songs to what plays here, from their phones.',
};

let backWired = false;
function wireBack() {
  if (backWired || !$('hubBack')) return;
  backWired = true;
  $('hubBack').addEventListener('click', () => go('hub'));
}

async function load(r) {
  if (loading) { again = true; return; }
  loading = true;
  try {
    info = await get('/api/friends');
    if (info.available !== false && info.name) {
      const c = await post('/api/friends/chats', {});
      if (c._ok) chats = c.chats || [];
      if (open) {
        const t = await post('/api/friends/chat', {identity: open});
        thread = t._ok ? t.thread || [] : [];
        const row = chats.find(x => x.identity === open);
        if (row && row.unread && document.body.dataset.page === 'hub' && !document.hidden) {
          post('/api/friends/chat/read', {identity: open});
          row.unread = 0;
        }
      }
    }
    rev = r;
  } catch (_) { /* the next state tries again */ } finally {
    loading = false;
    draw();
    if (again) { again = false; load((app.S && app.S.friends || {}).rev); }
  }
}

async function act(action, body, done) {
  const r = await post('/api/friends/' + action, body || {});
  if (r._ok) { info = r; if (done) done(r); draw(); }
  return r;
}

const friendOf = id => ((info && info.friends) || []).find(f => f.identity === id);
const songLine = song => (song && song.title || 'Something') + (song && song.artist ? ' · ' + song.artist : '');
const head = t => el('div', {class: 'tg-head'}, t);

function draw() {
  if (!$('tgSide')) return;
  const note = t => el('div', {class: 'small mute', style: 'padding-bottom:8px'}, t);
  if (!info) { fill('hubSide', note('Loading…'), household()); fill('tgSide', note('Loading…')); fill('tgPane'); return; }
  if (info.available === false || info.starting) {
    const t = info.starting ? 'Friends are starting…' : 'Friends can\'t run on this computer: its link library is missing.';
    fill('hubSide', note(t), household());
    fill('tgSide', note(t), jarvisRow());
    fill('tgPane');
    return;
  }
  if (!info.name) {
    fill('hubSide', note('Name your household for friends first.'), btn('Set up friends', () => go('hub/friends'), '', 'plus'), household());
    fill('tgSide', head('Chats'), jarvisRow());
    fill('tgPane', el('div', {class: 'tg-empty'}, 'Once you have friends, your chats with them show here.'));
    return;
  }
  fill('hubSide', requests(), playing(), withFriends(), household());
  const rows = chatRows();
  fill('tgSide', head('Chats'), jarvisRow(), ...rows,
    rows.length ? null : el('div', {class: 'small mute', style: 'padding:10px 0'}, 'No chats yet. ', btn('Add a friend', () => go('hub/friends'), 'ghost', 'plus')));
  drawPane();
}

// ── Left side ──

function requests() {
  const asks = (info.friends || []).filter(f => f.state === 'pendingIn');
  if (!asks.length) return null;
  return el('div', {}, head('Friend requests'), ...asks.map(f => el('div', {class: 'tg-row'},
    el('div', {class: 'grow'}, el('div', {}, f.name), el('div', {class: 'tiny mute'}, 'Wants to be friends')),
    btn('Accept', () => act('accept', {identity: f.identity}, () => notify('You and ' + f.name + ' are friends'))),
    btn('Decline', () => act('decline', {identity: f.identity}), 'ghost'))));
}

function playing() {
  const L = info.listen || {}, now = info.now || [], rows = [];
  if (L.following) {
    rows.push(el('div', {class: 'tg-row'},
      el('div', {class: 'grow small'}, badge('Listening along', 'acc'), ' with ' + L.following.name,
        el('div', {class: 'tiny mute'}, L.following.song ? songLine(L.following.song) + (L.following.playing ? '' : ' · paused') : 'Waiting for a song')),
      btn('Leave', () => act('listen/leave'), 'ghost')));
  }
  const lead = L.leading || [];
  if (lead.length) {
    rows.push(el('div', {class: 'tg-row'},
      el('div', {class: 'grow small'}, lead.map(x => x.name).join(', ') + (lead.length === 1 ? ' is' : ' are') + ' listening along with you'),
      btn('Stop', () => act('listen/stop'), 'ghost')));
    for (const x of lead.filter(x => x.can_hand_over)) {
      rows.push(el('div', {class: 'tg-row'}, el('div', {class: 'grow tiny mute'}, 'Let ' + x.name + ' choose the songs'),
        btn('Hand over', () => act('listen/handover', {device: x.device}), 'ghost')));
    }
  }
  for (const n of now) {
    if (L.following && L.following.friend === n.friend) continue;
    const m = n.match || {};
    const tag = m.where === 'none' ? badge('Not in your library', 'dev') : m.confidence === 'probable' ? badge('Probably in yours', 'warn') : badge('In your library', 'ok');
    rows.push(el('div', {class: 'tg-row'},
      el('div', {class: 'grow small'}, n.name + (n.playing ? ' is playing' : ' paused'),
        el('div', {class: 'tiny mute'}, songLine(n.song), ' ', tag)),
      n.can_listen ? btn('Listen along', () => act('listen/join', {friend: n.friend}), 'ghost', 'play') : null));
  }
  return rows.length ? el('div', {}, head('Playing now'), ...rows) : null;
}

function jarvisRow() {
  return el('a', {class: 'tg-chat', href: '#tools/jarvis'},
    el('span', {class: 'tg-av jarvis'}, 'J'),
    el('div', {class: 'grow'}, el('div', {}, 'Jarvis'), el('div', {class: 'tiny mute ell'}, 'Ask to play, queue, search or look into your library')));
}

function lastLine(c) {
  if (c.state === 'pendingOut') return 'Waiting for them to accept';
  if (c.state === 'pendingIn') return 'Wants to be friends';
  if (!c.last) return 'Say hello, or send a song';
  return (c.last_out ? 'You: ' : '') + c.last;
}

function chatRows() {
  const muted = new Set(((info.notify || {}).muted) || []);
  return chats.filter(c => c.state === 'friend' || c.state === 'pendingOut').map(c => el('a', {
    class: 'tg-chat' + (c.identity === open ? ' on' : ''), href: '#hub/' + encodeURIComponent(c.identity),
  },
  el('span', {class: 'tg-av'}, (c.name || '?').slice(0, 1).toUpperCase()),
  el('div', {class: 'grow', style: 'min-width:0'},
    el('div', {class: 'row', style: 'gap:6px'}, el('span', {class: 'grow ell', style: c.unread ? 'font-weight:600' : ''}, c.name),
      muted.has(c.identity) ? el('span', {class: 'tiny faint', title: 'Muted'}, 'muted') : null,
      el('span', {class: 'tiny faint'}, c.last ? hhmm(c.at) : '')),
    el('div', {class: 'tiny mute ell'}, lastLine(c))),
  c.unread ? badge(String(c.unread), 'acc') : null));
}

function withFriends() {
  if (!(info.friends || []).some(f => f.state === 'friend')) {
    return el('div', {class: 'small mute', style: 'padding:10px 0'}, 'No friends yet. ', btn('Add one', () => go('hub/friends'), 'ghost', 'plus'));
  }
  const n = k => info[k] ? ' (' + info[k] + ' new)' : '';
  return el('div', {}, head('With friends'), el('div', {class: 'btns', style: 'flex-wrap:wrap'},
    btn('Songs' + n('unread'), () => openInbox(), 'ghost', 'note'),
    btn('Shared playlists' + n('shared_new'), () => openShared(), 'ghost', 'list'),
    btn('Taste', () => openTaste(), 'ghost', 'spark'),
    btn('Presets' + n('presets_new'), () => openPresets(), 'ghost', 'sliders')));
}

function household() {
  const unread = chats.reduce((n, c) => n + (c.unread || 0), 0);
  return el('div', {}, head('Your hub'), el('div', {class: 'btns', style: 'flex-wrap:wrap'},
    btn('Friends', () => go('hub/friends'), 'ghost'),
    btn('Messages' + (unread ? ' (' + unread + ' unread)' : ''), () => go('hub/messages'), 'ghost'),
    btn(((app.S || {}).party || {}).on ? 'Party is on' : 'Party', () => go('hub/party'), 'ghost'),
    btn('Network', () => go('devices'), 'ghost')));
}

// ── The household's graph (the Network page's, without its inspector) ──

let net = null, netAt = 0, netBusy = false, netSig = '';
async function pullNet() {
  if (document.hidden || netBusy || Date.now() - netAt < 5000) return drawNet();
  netBusy = true;
  try {
    netAt = Date.now();
    const g = await get('/api/network/graph');
    net = g && Array.isArray(g.nodes) && g.nodes.length ? g : null;
  } catch (_) {
  } finally { netBusy = false; }
  drawNet();
}

function drawNet() {
  const host = $('hubNet');
  if (!host || host.closest('[hidden]')) return;
  if (!host.firstChild) {
    host.replaceChildren(
      el('div', {class: 'ng-head'}, el('div', {class: 'tg-head', style: 'padding:0'}, 'Network'),
        btn('Open Network', () => go('devices'), 'ghost')),
      el('div', {class: 'ng-stage'}),
      el('div', {class: 'ng-foot small mute'}));
  }
  const [, stage, foot] = host.children;
  if (!net) {
    netSig = '';
    stage.replaceChildren(el('div', {class: 'small mute', style: 'padding:24px;text-align:center;width:100%'}, 'Looking at your household…'));
    return;
  }
  const sig = JSON.stringify(net);
  if (sig !== netSig || !stage.querySelector('svg.ng')) {
    netSig = sig;
    const open = () => go('devices');
    drawGraph(stage, net, 'links', {node: open, edge: open});
  }
  const msg = net.nodes.length > 1 ? 'Click a device or a link for the Network page.' : 'Nothing paired yet. Pair a phone on the Network page.';
  if (foot.textContent !== msg) foot.textContent = msg;
}

// ── The open chat ──

function drawPane() {
  const f = open && friendOf(open);
  if (!f) {
    fill('tgPane', el('div', {class: 'tg-empty'}, open ? 'That friend isn\'t here anymore.' : 'Pick a chat. Messages are plain text, and songs go as their names: each of you plays your own copy.'));
    return;
  }
  const muted = (((info.notify || {}).muted) || []).includes(f.identity);
  const canWrite = f.state === 'friend' && f.messages !== false;
  const list = el('div', {class: 'tg-thread', id: 'tgThread'},
    ...(thread.length ? thread.map(bubble) : [el('div', {class: 'tg-empty'}, 'No messages yet.')]));
  if (!composer) {
    composer = el('textarea', {rows: '2', maxlength: '2000', placeholder: 'Message', 'aria-label': 'Message'});
    composer.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send(); } });
    sendBtn = btn('Send', () => send(), '', 'send');
  }
  composer.disabled = !canWrite;
  composer.placeholder = canWrite ? 'Message ' + f.name : f.state === 'friend' ? f.name + '\'s Mai An can\'t take messages yet' : 'Once they accept, you can write';
  fill('tgPane',
    el('div', {class: 'tg-top'},
      el('div', {class: 'grow'}, el('div', {class: 'tg-name'}, f.name),
        el('div', {class: 'tiny mute'}, f.last_seen ? 'in touch ' + agoMs(f.last_seen) : 'not in touch yet')),
      f.state === 'friend' && f.cards !== false ? btn('Send a song', () => pickSong(f), 'ghost', 'note') : null,
      btn(muted ? 'Unmute' : 'Mute', () => act('notify/mute', {identity: f.identity, on: !muted}, () => notify(muted ? f.name + ' can notify you again' : 'No notifications from ' + f.name)), 'ghost'),
      btn('What ' + f.name + ' can see', () => go('hub/friends'), 'ghost')),
    list,
    el('div', {class: 'tg-compose'}, composer, sendBtn),
    el('div', {class: 'tiny faint', style: 'padding-top:4px'}, 'Plain text. Download links stay plain text and never open.'));
  list.scrollTop = list.scrollHeight;
}

function bubble(m) {
  const at = el('div', {class: 'tiny faint'}, hhmm(m.at),
    m.out && m.state === 'waiting' ? ' · goes when they\'re online' : '',
    m.out && m.state === 'refused' ? ' · not accepted' : '');
  let body;
  if (m.type === 'message') {
    body = el('div', {class: 'tg-text'}, ...(m.spans
      ? m.spans.map(x => x.url ? el('a', {href: x.url, target: '_blank', rel: 'noopener noreferrer nofollow'}, x.text) : x.text)
      : [m.text]));
  } else if (m.type === 'songCard') {
    const s = m.song || {}, mt = m.match || {};
    const ref = mt.song ? 'song:' + mt.song : null;
    const tag = m.out ? null : !ref ? badge('Not in your library', 'dev') : mt.confidence === 'probable' ? badge('Probably', 'warn') : null;
    const q = [s.artist, s.title].filter(Boolean).join(' ');
    body = el('div', {class: 'tg-card'},
      el('div', {class: 'grow'}, el('div', {style: 'font-weight:600'}, s.title || 'A song', ' ', tag),
        el('div', {class: 'tiny mute'}, [s.artist, s.album].filter(Boolean).join(' · ') + (m.start_ms ? ' · from ' + clock(m.start_ms) : '')),
        m.note ? el('div', {class: 'small', style: 'padding-top:4px;white-space:pre-wrap'}, m.note) : null),
      ref ? btn('Play', () => {
        app.playPaths([ref], 0, '“' + (s.title || 'Song') + '”');
        if (m.start_ms) setTimeout(() => post('/api/now/cmd', {op: 'seek', ms: m.start_ms}), 700);
      }, m.out ? 'ghost' : '', 'play')
        : m.out ? null : btn('Find this', () => app.searchOnline(q, 'qobuz'), 'ghost', 'search'));
  } else {
    body = el('div', {class: 'tg-card'},
      el('div', {class: 'grow'}, el('div', {style: 'font-weight:600'}, m.name || 'A preset', ' ', badge(m.kind === 'eq' ? 'EQ' : 'Punch', 'dev')),
        m.note ? el('div', {class: 'small'}, m.note) : null),
      m.out ? null : btn('Open', () => openPresets(), 'ghost'));
  }
  return el('div', {class: 'tg-msg' + (m.out ? ' out' : '')}, body, at);
}

async function send() {
  const text = composer.value.trim();
  if (!text || busy || !open) return;
  busy = true;
  sendBtn.disabled = true;
  try {
    const r = await post('/api/friends/chat/send', {identity: open, text});
    if (r._ok) {
      composer.value = '';
      thread = r.thread || thread;
      info = r;
      if (!r.sent) notify('It goes when they\'re online');
      draw();
      composer.focus();
    }
  } finally { busy = false; sendBtn.disabled = false; }
}

/// A song from this library, sent to [f] as a card (its name, never the file).
function pickSong(f) {
  const find = el('input', {type: 'search', placeholder: 'Find a song in your library…', 'aria-label': 'Song'});
  const res = el('div', {class: 'results', style: 'max-height:320px'});
  const note = el('input', {type: 'text', maxlength: '500', placeholder: 'A note (optional)', 'aria-label': 'Note', style: 'width:100%;margin-top:8px'});
  const sheet = openSheet({title: 'Send ' + f.name + ' a song', subtitle: 'They get its name and artist, and play their own copy.', body: el('div', {}, find, res, note), width: '520px',
    actions: [btn('Cancel', () => sheet.close(), 'ghost')]});
  const pick = async (ref, title) => {
    const r = await post('/api/friends/send', {to: [f.identity], ref, note: note.value});
    if (!r._ok) return;
    sheet.close();
    notify(r.held ? '“' + title + '” goes when they\'re online' : 'Sent “' + title + '”');
    load((app.S && app.S.friends || {}).rev);
  };
  const row = (t, label) => el('button', {class: 'mi', type: 'button', onclick: () => pick(t.p, t.t)}, icon('note'),
    el('div', {class: 'grow', style: 'text-align:left'}, el('div', {}, t.t || 'Untitled'), el('div', {class: 'tiny mute'}, [label, t.a].filter(Boolean).join(' · '))));
  const np = app.NP && app.NP.path ? {p: app.NP.path, t: app.NP.title, a: app.NP.artist} : null;
  if (np) res.append(row(np, 'Playing now'));
  let tm;
  find.addEventListener('input', () => { clearTimeout(tm); tm = setTimeout(async () => {
    const q = find.value.trim();
    const r = q ? ((await get('/api/library/search?q=' + encodeURIComponent(q)).catch(() => null)) || {}).tracks || [] : [];
    res.replaceChildren(...(q ? [] : np ? [row(np, 'Playing now')] : []), ...r.slice(0, 30).map(t => row(t)),
      ...(q && !r.length ? [el('div', {class: 'small mute', style: 'padding:8px 4px'}, 'No songs match.')] : []));
  }, 180); });
  setTimeout(() => find.focus(), 30);
}
''';
