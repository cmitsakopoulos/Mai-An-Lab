/// The Hub (`/js/pages/together.js`, PLAN_5.3 T6; was Together): the
/// household network with its inspector (devices.js renderNetwork; the
/// Network page until 5.3), friends' chats, who is playing now and
/// listening along, requests, Jarvis (first of the chats, with its own
/// pane: 5.3 fixes H4), and the ways into Friends,
/// Messages and Party. The phone's Hub tab shows the same.
///
/// Safe side (5.3): plain text and song cards only. Links open only when
/// core's chatSpans marks them (never download links), nothing is fetched
/// to preview them, and a song not in this library only opens Search.
const uiPageTogetherJs = r'''
import {renderHealth} from '/js/health.js';
import {$, el, fill, badge, btn, post, get, notify, agoMs, hhmm, clock, go, icon, copyText} from '/js/core.js';
import {openSheet} from '/js/components.js';
import {renderAssistant, leaveAssistant} from '/js/pages/assistant.js';
import {app} from '/js/state.js';
import {openInbox, openShared, openTaste, openPresets, renderFriends, openAddFriend} from '/js/friends.js';
import {renderParty} from '/js/party.js';
import {renderNetwork, NET_SUBS} from '/js/pages/devices.js';

let rev = null, info = null, chats = [], loading = false, again = false;
let open = '', thread = [];

/// Called with every state: fetches again when friends changed, or a
/// different chat was opened (`#hub/<identity>`). `#hub/health`, `care`
/// and `offload` show the home with that device's card open.
export function renderTogether(s) {
  wireBack();
  const sub = app.sub || '';
  const view = sub === 'friends' || sub === 'party' ? sub : sub === '' || NET_SUBS.includes(sub) ? 'home' : 'chats';
  if ($('hubChats')) {
    $('hubHome').hidden = view !== 'home';
    $('hubChats').hidden = view !== 'chats';
    $('hubFriends').hidden = view !== 'friends';
    $('hubParty').hidden = view !== 'party';
    // Home has no bar at all (5.3 fixes H1): the tiles say where to go.
    // Messages has its own ‹ Hub beside "Chats" (H3).
    $('hubBar').hidden = view === 'home' || view === 'chats';
    // Messages fits the window: only the chat list and thread scroll, so
    // ‹ Hub never scrolls out of sight while writing (H2).
    document.body.classList.toggle('hub-chats', view === 'chats');
    // So does the home: the graph stays put, the inspector scrolls in its
    // card (H5).
    document.body.classList.toggle('hub-fit', view === 'home');
    if (view === 'chats' || view === 'home') requestAnimationFrame(fit);
    if ($('pageTitle')) $('pageTitle').textContent = VIEW_TITLE[view];
  }
  drawTiles(s, view);
  if (view !== 'chats') showJarvis(s, false);
  if (view === 'friends') return renderFriends(s);
  // Party carries the friends' listen-along and shared things (H7), so it
  // loads friends too.
  if (view === 'party') renderParty(s);
  if (view === 'home') { renderHealth(s); renderNetwork(s); }
  const want = view === 'chats' && sub !== 'messages' && sub !== 'chats' ? sub : '';
  const r = (s.friends || {}).rev;
  showJarvis(s, want === 'jarvis');
  if (want !== open) { open = want; thread = []; resetPane(); load(r); return; }
  if (r !== rev) load(r);
  else if (!info) draw();
}

const VIEW_TITLE = {home: 'Hub', chats: 'Messages', friends: 'Friends', party: 'Party'};

let backWired = false;
function wireBack() {
  if (backWired || !$('hubBack')) return;
  backWired = true;
  $('hubBack').addEventListener('click', () => go('hub'));
  if ($('tgBack')) $('tgBack').addEventListener('click', () => go('hub'));
  addEventListener('resize', fit);
  if ($('mini') && window.ResizeObserver) new ResizeObserver(fit).observe($('mini'));
}

/// Messages (H3) and the home (H5) reach from just under the top bar to
/// just above the mini player, or the bottom of the window when nothing
/// plays. The home fits only on a window wide and tall enough for the
/// graph beside the inspector (ui_style's FIT query); otherwise it scrolls.
const FIT = '(min-width:1021px) and (min-height:620px)';
function fit() {
  if (document.body.dataset.page !== 'hub') return;
  const chats = $('hubChats'), home = $('hubHome');
  const tg = chats && !chats.hidden ? chats : home && !home.hidden ? home : null;
  if (!tg) return;
  if (tg === home && !matchMedia(FIT).matches) { home.style.height = ''; return; }
  const top = tg.getBoundingClientRect().top + scrollY;
  const mini = $('mini');
  const bottom = mini && !mini.hidden && mini.offsetHeight ? mini.getBoundingClientRect().top - 12 : innerHeight - 12;
  tg.style.height = Math.max(tg === home ? 460 : 320, Math.floor(bottom - top)) + 'px';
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
        const id = open;
        const t = await post('/api/friends/chat', {identity: id, limit});
        if (id === open && t._ok) { thread = t.thread || []; more = !!t.more; }
        const row = chats.find(x => x.identity === open);
        // The unread line goes where the chat was left, once per opening.
        if (row && known === null && !unreadFrom) unreadFrom = row.unread || 0;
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
  if (!info) { fill('tgSide', note('Loading…')); fill('tgPane'); ticker([]); return; }
  if (info.available === false || info.starting) {
    const t = info.starting ? 'Friends are starting…' : 'Friends can\'t run on this computer: its link library is missing.';
    withCard();
    ticker([]);
    fill('tgSide', note(t), jarvisRow());
    fill('tgPane');
    return;
  }
  if (!info.name) {
    withCard();
    ticker([]);
    fill('tgSide', jarvisRow());
    fill('tgPane', el('div', {class: 'tg-empty'}, 'Once you have friends, your chats with them show here.'));
    return;
  }
  withCard(playing(), withFriends());
  ticker(activity());
  const rows = chatRows();
  fill('tgSide', jarvisRow(), ...rows,
    rows.length ? null : el('div', {class: 'small mute', style: 'padding:10px 0'}, 'No chats yet. ', btn('Add a friend', () => openAddFriend(() => go('hub/friends')), 'ghost', 'plus')));
  drawPane();
}

// ── Left side ──

/// Party's "With friends" card (H7): listen along and what friends share.
function withCard(...parts) {
  const kids = parts.filter(Boolean);
  if ($('partyWithCard')) $('partyWithCard').hidden = !kids.length;
  fill('partyWith', ...kids);
}

/// Friend activity for the Friends tile, one short line each (H6).
function activity() {
  const out = [], L = info.listen || {};
  for (const f of (info.friends || []).filter(f => f.state === 'pendingIn')) out.push({ic: 'people', t: f.name + ' wants to be friends'});
  if (L.joining && !L.following) out.push({ic: 'play', t: 'Joining ' + L.joining.name + '…'});
  if (L.following) out.push({ic: 'play', t: 'Listening along with ' + L.following.name});
  const lead = L.leading || [];
  if (lead.length) out.push({ic: 'people', t: lead.map(x => x.name).join(', ') + (lead.length === 1 ? ' is' : ' are') + ' listening along with you'});
  for (const n of info.now || []) {
    if (L.following && L.following.friend === n.friend) continue;
    const song = n.song || {};
    out.push({ic: n.playing ? 'play' : 'note', t: n.name + (n.playing ? ' is playing ' : ' paused ') + (song.title || 'something') + (song.artist ? ' · ' + song.artist : '')});
  }
  const count = (k, one, many) => { const v = info[k] || 0; if (v) out.push({ic: 'note', t: v === 1 ? one : v + ' ' + many}); };
  count('unread', 'A new song from a friend', 'new songs from friends');
  count('shared_new', 'A new shared playlist', 'new shared playlists');
  count('presets_new', 'A new sound preset from a friend', 'new sound presets from friends');
  return out;
}

/// The Friends tile's rolling line (H6): each item slides up in turn every
/// few seconds; with nothing going on, the tile keeps its usual line.
const TICK_MS = 4200;
const tk = {items: [], i: 0, sig: '', timer: null};
function ticker(items) {
  const sig = JSON.stringify(items);
  if (sig !== tk.sig) { tk.sig = sig; tk.items = items; if (tk.i >= items.length) tk.i = 0; tickShow(false); }
  clearInterval(tk.timer); tk.timer = null;
  if (tk.items.length > 1) tk.timer = setInterval(() => {
    if (document.hidden || document.body.dataset.page !== 'hub' || $('hubHome').hidden) return;
    tk.i = (tk.i + 1) % tk.items.length; tickShow(true);
  }, TICK_MS);
}
function tickShow(roll) {
  const tile = document.querySelector('#hubTiles .t-friends');
  if (!tile) return;
  const line = tile.querySelector('.hub-tile-s');
  let box = tile.querySelector('.hub-tick');
  if (!tk.items.length) { if (box) box.remove(); if (line) line.hidden = false; return; }
  if (line) line.hidden = true;
  if (!box) { box = el('span', {class: 'hub-tick', 'aria-live': 'polite'}); tile.querySelector('.hub-tile-txt').append(box); }
  const it = tk.items[tk.i];
  const next = el('span', {class: 'hub-tick-l' + (roll ? ' in' : '')}, icon(it.ic), el('span', {class: 'ell'}, it.t));
  const old = [...box.children];
  if (roll) for (const o of old) { o.classList.add('out'); setTimeout(() => o.remove(), 450); }
  else for (const o of old) o.remove();
  box.append(next);
}

function playing() {
  const L = info.listen || {}, now = info.now || [], rows = [];
  if (L.joining && !L.following) {
    rows.push(el('div', {class: 'tg-row'},
      el('div', {class: 'grow small'}, 'Joining ' + L.joining.name + '…', el('div', {class: 'tiny mute'}, 'Asking their Mai An'))));
  }
  if (L.following) {
    const f = L.following, song = f.song && f.song.title;
    const how = !song ? 'Nothing is playing yet' : f.status === 'loading' ? 'Getting ' + song + ' ready…' : f.status === 'held' ? song + ' · paused here'
      : f.status === 'waiting' ? song + ' can\'t play here · waiting for the next song' : songLine(f.song) + (f.playing ? '' : ' · ' + f.name + ' paused');
    rows.push(el('div', {class: 'tg-row'},
      el('div', {class: 'grow small'}, badge('Listening along', 'acc'), ' with ' + L.following.name,
        el('div', {class: 'tiny mute'}, how)),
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
    if ((L.following || L.joining || {}).friend === n.friend) continue;
    const m = n.match || {};
    const tag = m.where === 'none' ? badge('Not in your library', 'dev') : m.confidence === 'probable' ? badge('Probably in yours', 'warn') : badge('In your library', 'ok');
    rows.push(el('div', {class: 'tg-row'},
      el('div', {class: 'grow small'}, n.name + (n.playing ? ' is playing' : ' paused'),
        el('div', {class: 'tiny mute'}, songLine(n.song), ' ', tag)),
      n.can_listen ? btn('Listen along', () => act('listen/join', {friend: n.friend}), 'ghost', 'play') : null));
  }
  return rows.length ? el('div', {}, head('Playing now'), ...rows) : null;
}

/// Jarvis lives in Messages as a chat of its own (5.3 fixes H4): its pane
/// (#tgJarvis, page_assistant.dart) takes the place of the thread, and its
/// phone subscription stops once another chat or page is opened.
let jarvisOn = false;
function showJarvis(s, on) {
  if ($('tgJarvis')) { $('tgJarvis').hidden = !on; $('tgPane').hidden = on; }
  if ($('jarvisAv') && !$('jarvisAv').firstChild) $('jarvisAv').append(icon('bot'));
  if (on) renderAssistant(s);
  else if (jarvisOn) leaveAssistant();
  jarvisOn = on;
}

function jarvisRow() {
  return el('a', {class: 'tg-chat' + (open === 'jarvis' ? ' on' : ''), href: '#hub/jarvis'},
    el('span', {class: 'tg-av jarvis'}, icon('bot')),
    el('div', {class: 'grow'}, el('div', {}, 'Jarvis'), el('div', {class: 'tiny mute ell'}, 'Ask to play, queue, search or look into your library')));
}

function lastLine(c) {
  if (c.state === 'pendingOut') return 'Waiting for them to accept';
  if (c.state === 'pendingIn') return 'Wants to be friends';
  if (!c.last) return 'Say hello, or send a song';
  if (!c.last_out) return c.last;
  // Your last one shows how far it got, the same ticks as the bubbles (C9).
  const t = TICK[c.last_state];
  return [t ? el('span', {class: 'tg-tick ' + c.last_state, title: t[1]},
    t[0] === 'checks' ? el('span', {class: 'tg-checks'}, icon('check'), icon('check')) : icon(t[0])) : null, c.last];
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
    el('div', {class: 'tiny mute ell tg-last'}, lastLine(c))),
  c.unread ? badge(String(c.unread), 'acc') : null));
}

/// The friends' extras under the tiles, as quiet links; only with a friend.
function withFriends() {
  if (!(info.friends || []).some(f => f.state === 'friend')) return null;
  const n = k => info[k] ? el('span', {class: 'hub-new'}, String(info[k])) : null;
  const link = (t, run, ic, k) => el('button', {class: 'hub-link', type: 'button', onclick: run}, icon(ic), t, k ? n(k) : null);
  return el('div', {}, head('Shared with you'), el('div', {class: 'hub-links'},
    link('Songs', () => openInbox(), 'note', 'unread'),
    link('Shared playlists', () => openShared(), 'list', 'shared_new'),
    link('Taste', () => openTaste(), 'spark'),
    link('Presets', () => openPresets(), 'sliders', 'presets_new')));
}

/// The Hub's three tiles (PLAN_5.3_HUB_POLISH H3), in the phone's words
/// (core's hub lines, `s.hub`), and the Add friend button.
let tilesSig = '';
function drawTiles(s, view) {
  const host = $('hubTiles');
  if (!host) return;
  const h = s.hub || {};
  const fr = s.friends || {};
  const right = $('hubRight');
  if (right) {
    // Add friend lives on Friends only (H1).
    const want = view === 'friends';
    if (want && !right.firstChild) right.append(btn('Add friend', () => openAddFriend(() => go('hub/friends')), '', 'plus'));
    if (!want && right.firstChild) right.replaceChildren();
  }
  const sig = JSON.stringify(h) + (fr.rev || '');
  if (sig === tilesSig && host.childElementCount) return;
  tilesSig = sig;
  const tile = (id, ic, t, href) => {
    const x = t || {};
    const badgeN = x.badge || 0;
    return el('a', {class: 'hub-tile t-' + id + (x.live ? ' live' : '') + (badgeN ? ' has-new' : ''), href: '#' + href},
      el('span', {class: 'hub-tile-ic'}, icon(ic), x.live ? el('span', {class: 'hub-live', title: 'On now'}) : null),
      el('span', {class: 'hub-tile-txt'},
        el('span', {class: 'hub-tile-t'}, x.title || ''),
        el('span', {class: 'hub-tile-s ell'}, x.line || '')),
      badgeN ? el('span', {class: 'hub-count', 'aria-label': badgeN + ' new'}, badgeN > 99 ? '99+' : String(badgeN)) : el('span', {class: 'hub-tile-go'}, icon('arrow')));
  };
  host.replaceChildren(
    tile('friends', 'people', h.friends || {title: 'Friends'}, 'hub/friends'),
    tile('messages', 'chat', h.messages || {title: 'Messages'}, 'hub/messages'),
    tile('party', 'party', h.party || {title: 'Party'}, 'hub/party'));
  tickShow(false);
}

// ── The open chat ──
//
// PLAN_5.3_FIXES C8: the pane is built once per open chat and its parts
// are updated in place, so a new state never jumps the scroll or takes
// the cursor out of the box. Bubbles carry their time and ticks inside,
// in the way people know from phone messengers: a clock until it reached
// them, two ticks once it did, and a warning when it can't (click it for
// why, and to try again). Under your newest one, the same in words.

let pane = null;          // {id, top, banner, list, jump, composer, sendBtn, songBtn}
let limit = 300, more = false, earlier = false;
let pending = [];         // optimistic bubbles: {key, text, at, failed}
const newId = () => [...crypto.getRandomValues(new Uint8Array(12))].map(b => b.toString(16).padStart(2, '0')).join('');
let known = null;         // keys already shown, for the slide-in of new ones
let unreadFrom = 0;       // how many unread when the chat was opened
let threadSig = '';

const GAP = 5 * 60e3;
const sameDay = (a, b) => new Date(a).toDateString() === new Date(b).toDateString();
const shown = m => m.out ? m.at : (m.sent_at || m.at);
function chatDay(t) {
  const d = new Date(t), now = new Date();
  if (sameDay(t, now)) return 'Today';
  if (sameDay(t, now.getTime() - 864e5)) return 'Yesterday';
  if (now - d < 6 * 864e5) return d.toLocaleDateString([], {weekday: 'long'});
  return d.toLocaleDateString([], d.getFullYear() === now.getFullYear() ? {day: 'numeric', month: 'short'} : {day: 'numeric', month: 'short', year: 'numeric'});
}
const hm = t => new Date(t).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'});
const full = t => new Date(t).toLocaleString([], {weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit'});

function resetPane() {
  pane = null; limit = 300; more = false; earlier = false;
  pending = []; known = null; unreadFrom = 0; threadSig = '';
}

function drawPane() {
  if (open === 'jarvis') { pane = null; return; }
  const f = open && friendOf(open);
  if (!f) {
    pane = null;
    fill('tgPane', el('div', {class: 'tg-empty'}, open ? 'That friend isn\'t here anymore.' : 'Pick a chat. Messages are plain text, and songs go as their names: each of you plays your own copy.'));
    return;
  }
  if (!pane || pane.id !== f.identity || !pane.list.isConnected) buildPane(f);
  drawTop(f);
  const canWrite = f.state === 'friend' && f.messages !== false;
  pane.banner.hidden = !(f.state === 'friend' && f.messages === false);
  pane.banner.textContent = f.name + '\'s Mai An is older and can\'t take messages yet. They can update it from Settings.';
  pane.composer.disabled = !canWrite;
  pane.composer.placeholder = canWrite ? 'Message ' + f.name : f.state === 'friend' ? f.name + '\'s Mai An can\'t take messages yet' : 'Once they accept, you can write';
  pane.songBtn.hidden = !(f.state === 'friend' && f.cards !== false);
  syncSend();
  drawThread();
}

function buildPane(f) {
  const composer = el('textarea', {rows: '1', maxlength: '2000', 'aria-label': 'Message'});
  composer.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); send(); } });
  composer.addEventListener('input', () => { grow(composer); syncSend(); });
  const sendBtn = el('button', {class: 'tg-send', type: 'button', title: 'Send (Enter)', 'aria-label': 'Send', onclick: () => send()}, icon('send'));
  const songBtn = el('button', {class: 'tg-icbtn', type: 'button', title: 'Send a song', 'aria-label': 'Send a song', onclick: () => { const x = friendOf(open); if (x) pickSong(x); }}, icon('note'));
  const list = el('div', {class: 'tg-thread', id: 'tgThread', role: 'log', 'aria-live': 'polite'});
  const jump = el('button', {class: 'tg-jump', type: 'button', title: 'Latest messages', 'aria-label': 'Latest messages', hidden: true, onclick: () => toBottom(true)}, icon('down'), el('span', {class: 'tg-jump-n'}));
  list.addEventListener('scroll', () => { if (nearBottom()) { jump.hidden = true; jump.lastChild.textContent = ''; } else jump.hidden = false; });
  const top = el('div', {class: 'tg-top'});
  const banner = el('div', {class: 'tg-banner', hidden: true});
  pane = {id: f.identity, top, banner, list, jump, composer, sendBtn, songBtn};
  fill('tgPane', top, banner,
    el('div', {class: 'tg-wrap'}, list, jump),
    el('div', {class: 'tg-compose'}, el('div', {class: 'tg-field'}, songBtn, composer), sendBtn),
    el('div', {class: 'tiny faint', style: 'padding-top:4px'}, 'Plain text. Download links stay plain text and never open.'));
  threadSig = '';
  setTimeout(() => composer.focus(), 0);
}

function drawTop(f) {
  const muted = (((info.notify || {}).muted) || []).includes(f.identity);
  fill(pane.top,
    el('span', {class: 'tg-av'}, (f.name || '?').slice(0, 1).toUpperCase()),
    el('div', {class: 'grow'}, el('div', {class: 'tg-name'}, f.name),
      el('div', {class: 'tiny mute'}, f.last_seen ? 'in touch ' + agoMs(f.last_seen) : 'not in touch yet')),
    btn(muted ? 'Unmute' : 'Mute', () => act('notify/mute', {identity: f.identity, on: !muted}, () => notify(muted ? f.name + ' can notify you again' : 'No notifications from ' + f.name)), 'ghost'),
    btn('What ' + f.name + ' can see', () => go('hub/friends'), 'ghost'));
}

function grow(t) { t.style.height = 'auto'; t.style.height = Math.min(t.scrollHeight, 160) + 'px'; }
function syncSend() { if (pane) pane.sendBtn.classList.toggle('on', !!pane.composer.value.trim() && !pane.composer.disabled); }
function nearBottom() { const l = pane.list; return l.scrollHeight - l.scrollTop - l.clientHeight < 48; }
function toBottom(smooth) {
  const l = pane.list;
  l.scrollTo({top: l.scrollHeight, behavior: smooth && !matchMedia('(prefers-reduced-motion: reduce)').matches ? 'smooth' : 'auto'});
  pane.jump.hidden = true; pane.jump.lastChild.textContent = '';
}

/// The items, in order: day chips, the unread line, then each item with
/// whether it starts or ends a run from the same side.
function drawThread() {
  // A pending bubble has the key it will be stored under: once the thread
  // holds it, it is the real one.
  const held = new Set(thread.map(m => m.key));
  pending = pending.filter(p => !held.has(p.key));
  const items = [...thread, ...pending.map(p => ({key: p.key, type: 'message', out: true, at: p.at, text: p.text, state: p.failed ? 'failed' : 'sending', local: true}))];
  const sig = JSON.stringify(items) + more;
  if (sig === threadSig) { earlier = false; return; }
  threadSig = sig;
  const l = pane.list;
  const first = known === null;
  const wasBottom = first || nearBottom();
  const fromBottom = l.scrollHeight - l.scrollTop;
  const prev = known || new Set();
  known = new Set(items.map(m => m.key));
  let fresh = 0;
  const kids = [];
  if (more) kids.push(el('div', {class: 'tg-earlier'}, btn('Earlier messages', () => { earlier = true; limit += 200; load((app.S && app.S.friends || {}).rev); }, 'ghost')));
  if (!items.length) kids.push(el('div', {class: 'tg-empty'}, 'No messages yet. Say hello, or send a song.'));
  const unreadAt = unreadFrom ? Math.max(0, thread.length - unreadFrom) : -1;
  items.forEach((m, i) => {
    const p = items[i - 1], n = items[i + 1];
    if (!p || !sameDay(shown(p), shown(m))) kids.push(el('div', {class: 'tg-day'}, el('span', {}, chatDay(shown(m)))));
    if (i === unreadAt && !m.out) kids.push(el('div', {class: 'tg-unread'}, el('span', {}, unreadFrom === 1 ? '1 unread message' : unreadFrom + ' unread messages')));
    const run = (a, b) => a && b && a.out === b.out && sameDay(shown(a), shown(b)) && Math.abs(shown(b) - shown(a)) < GAP;
    const isNew = !first && !prev.has(m.key);
    if (isNew && !m.out) fresh++;
    kids.push(bubble(m, !run(p, m), !run(m, n), isNew));
    if (m.out && i === items.length - 1) kids.push(status(m));
  });
  l.replaceChildren(...kids);
  if (earlier) { earlier = false; l.scrollTop = l.scrollHeight - fromBottom; }
  else if (wasBottom) toBottom(!first);
  else if (fresh) {
    pane.jump.hidden = false;
    const c = pane.jump.lastChild;
    c.textContent = String((+c.textContent || 0) + fresh);
  }
}

/// How your newest message went, in words under it.
function status(m) {
  const n = (friendOf(open) || {name: 'they'}).name;
  const t = {sending: 'Sending…', waiting: 'Pending · goes when ' + n + ' is online', delivered: 'Delivered',
    needs_update: 'Pending · ' + n + ' needs to update Mai An', refused: 'Not delivered · click it to see why'}[m.state] || '';
  return el('div', {class: 'tg-status' + (problem(m.state) ? ' bad' : '')}, t);
}

const TICK = {sending: ['clock', 'Sending…'], waiting: ['clock', 'Pending: they aren\'t online'], delivered: ['checks', 'Delivered'],
  refused: ['alert', 'Not delivered'], needs_update: ['alert', 'Their Mai An needs an update'], failed: ['alert', 'Couldn\'t send']};
const problem = s => s === 'refused' || s === 'needs_update' || s === 'failed';

function meta(m) {
  const t = TICK[m.state];
  return el('span', {class: 'tg-meta', title: full(shown(m)) + (m.out && t ? ' · ' + t[1] : '')}, hm(shown(m)),
    m.out && t ? el('span', {class: 'tg-tick ' + m.state}, t[0] === 'checks' ? el('span', {class: 'tg-checks'}, icon('check'), icon('check')) : icon(t[0])) : null);
}

function bubble(m, first, last, isNew) {
  let body;
  if (m.type === 'message') {
    body = el('div', {class: 'tg-text'}, ...(m.spans
      ? m.spans.map(x => x.url ? el('a', {href: x.url, target: '_blank', rel: 'noopener noreferrer nofollow'}, x.text) : x.text)
      : [m.text]), meta(m));
  } else if (m.type === 'song_card') {
    const s = m.song || {}, mt = m.match || {};
    const ref = mt.song ? 'song:' + mt.song : null;
    const tag = m.out ? null : !ref ? badge('Not in your library', 'dev') : mt.confidence === 'probable' ? badge('Probably', 'warn') : null;
    const q = [s.artist, s.title].filter(Boolean).join(' ');
    body = el('div', {class: 'tg-text tg-card'},
      el('div', {class: 'tg-card-row'},
        el('span', {class: 'tg-card-ic'}, icon('note')),
        el('div', {class: 'grow', style: 'min-width:0'}, el('div', {class: 'ell', style: 'font-weight:600'}, s.title || 'A song'),
          el('div', {class: 'tiny mute ell'}, [s.artist, s.album].filter(Boolean).join(' · ') + (m.start_ms ? ' · from ' + clock(m.start_ms) : '')),
          tag ? el('div', {style: 'padding-top:3px'}, tag) : null),
        ref ? btn('Play', () => {
          app.playPaths([ref], 0, '“' + (s.title || 'Song') + '”');
          if (m.start_ms) setTimeout(() => post('/api/now/cmd', {op: 'seek', ms: m.start_ms}), 700);
        }, m.out ? 'ghost' : '', 'play')
          : m.out ? null : btn('Find this', () => app.searchOnline(q), 'ghost', 'search')),
      m.note ? el('div', {class: 'tg-note'}, m.note) : null, meta(m));
  } else {
    body = el('div', {class: 'tg-text tg-card'},
      el('div', {class: 'tg-card-row'},
        el('span', {class: 'tg-card-ic'}, icon('sliders')),
        el('div', {class: 'grow'}, el('div', {style: 'font-weight:600'}, m.name || 'A preset', ' ', badge(m.kind === 'eq' ? 'EQ' : 'Punch', 'dev'))),
        m.out ? null : btn('Open', () => openPresets(), 'ghost')),
      m.note ? el('div', {class: 'tg-note'}, m.note) : null, meta(m));
  }
  const cls = 'tg-msg' + (m.out ? ' out' : '') + (first ? ' first' : '') + (last ? ' last' : '') + (isNew ? ' new' : '') + (m.out && problem(m.state) ? ' bad' : '');
  const row = el('div', {class: cls}, body);
  if (m.out && problem(m.state)) {
    row.append(el('button', {class: 'tg-why', type: 'button', title: 'Why?', 'aria-label': 'Not delivered: why?', onclick: () => details(m)}, icon('alert')));
  }
  body.addEventListener('contextmenu', e => { e.preventDefault(); details(m); });
  if (m.out && m.state !== 'delivered') body.addEventListener('click', e => { if (!e.target.closest('a,button')) details(m); });
  return row;
}

/// What happened to one item, and what can be done: copy, try again, delete.
function details(m) {
  const f = friendOf(open) || {name: 'them'};
  const lines = [];
  if (m.out) {
    const say = {
      sending: 'Sending now.',
      waiting: f.name + ' hasn\'t been reachable yet. Any device in your household keeps trying, and it goes as soon as they\'re online.',
      delivered: 'Delivered' + (m.delivered_at ? ' ' + full(m.delivered_at) : '') + '.',
      refused: (m.reason || 'They turned it down.') + ' It won\'t be tried again.',
      needs_update: f.name + '\'s Mai An is older and can\'t take this yet. It goes once they update.',
      failed: 'It didn\'t leave this computer. Your text is back in the box: try again.',
    }[m.state] || '';
    lines.push(el('p', {}, say));
    lines.push(el('div', {class: 'tiny mute'}, 'Written ' + full(m.at)));
  } else {
    lines.push(el('div', {class: 'tiny mute'}, 'Sent ' + full(shown(m)) + (m.sent_at && m.sent_at !== m.at ? ' · arrived ' + full(m.at) : '')));
  }
  const t = TICK[m.state];
  const sheet = openSheet({
    title: m.out ? (t ? t[1] : 'Your message') : 'From ' + f.name,
    body: el('div', {}, ...lines),
    width: '440px',
    actions: [
      m.type === 'message' ? btn('Copy', () => { copyText(m.text || ''); sheet.close(); }, 'ghost', 'copy') : null,
      m.out && (m.state === 'waiting' || m.state === 'needs_update') && !m.local ? btn('Try again now', async () => {
        sheet.close();
        const r = await post('/api/friends/chat/retry', {identity: open});
        if (r._ok) notify('Trying ' + f.name + ' now');
      }, '', 'refresh') : null,
      m.local ? null : btn('Delete', async () => {
        sheet.close();
        const r = await post('/api/friends/chat/delete', {identity: open, key: m.key});
        if (r._ok) { thread = thread.filter(x => x.key !== m.key); drawThread(); }
      }, 'ghost danger', 'trash'),
      btn('Close', () => sheet.close(), 'ghost'),
    ],
  });
}

async function send() {
  if (!pane || !open) return;
  const text = pane.composer.value.trim();
  if (!text || pane.composer.disabled) return;
  const id = open;
  const mid = newId();
  const p = {key: 'out:' + mid, text, at: Date.now()};
  unreadFrom = 0;
  pending.push(p);
  pane.composer.value = '';
  grow(pane.composer);
  syncSend();
  drawThread();
  pane.composer.focus();
  try {
    const r = await post('/api/friends/chat/send', {identity: id, text, wait: false, limit, id: mid});
    if (!r._ok) throw new Error();
    pending = pending.filter(x => x !== p);
    if (open === id) { thread = r.thread || thread; more = !!r.more; }
    info = r;
    draw();
  } catch (_) {
    pending = pending.filter(x => x !== p);
    if (open === id && pane && !pane.composer.value) { pane.composer.value = text; grow(pane.composer); syncSend(); }
    if (open === id) drawThread();
    notify('Couldn\'t send: your message is back in the box');
  }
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
