/// Home page module (`/js/pages/home.js`).
const uiPageHomeJs = r'''
import {app} from '/js/state.js';
import {
  $, post, el, icon, size, compact, ago, agoMs, dur, fill, badge, item, btn, go,
  qrPair, viaOf, awayInfo, linked, healthWarnings, H_, movingItems, ver, copyText, more,
} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

function greeting() {
  const h = new Date().getHours();
  return h < 5 ? 'Good night' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
}

export function renderHome(s) {
  const live = app.live;
  $('greet').textContent = greeting();
  $('homeSub').textContent = s.name + ' · ' + (s.ips.length ? s.ips[0] + ':' + s.port : 'no network') + (s.ffmpeg ? '' : ' · ffmpeg missing');
  const h = H_(), hero = $('hero');
  if (live) {
    const chips = [];
    if (h && h.battery && h.battery.level != null) chips.push(el('span', {class: 'chip'}, icon(h.battery.charging ? 'bolt' : 'battery'), h.battery.level + '%' + (h.battery.charging ? ' · charging' : '')));
    if (h && h.storage && h.storage.free != null) chips.push(el('span', {class: 'chip'}, icon('disk'), size(h.storage.free) + ' free'));
    if (live.app_version) chips.push(el('span', {class: 'chip'}, icon('phone'), 'Mai An ' + ver(live.app_version)));
    hero.replaceChildren(el('div', {class: 'row', style: 'gap:18px;align-items:flex-start'},
      el('div', {class: 'phone'}, icon('phone')),
      el('div', {class: 'grow'},
        el('h2', {}, live.name + ' is connected'),
        el('div', {class: 'lede'}, viaOf(live) + ' · checked in ' + ago(live.ago)),
        el('div', {class: 'chips'}, chips)),
      el('div', {class: 'btns'}, btn('Send music', () => go('transfers'), 'primary', 'send'), btn('Library', () => go('library'), '', 'search'))));
  } else {
    const why = s.last_client ? awayInfo(s) : null;
    hero.replaceChildren(el('div', {class: 'row', style: 'gap:18px;align-items:flex-start;flex-wrap:wrap'},
      el('div', {class: 'phone off'}, icon('phone')),
      el('div', {class: 'grow'},
        el('h2', {}, s.last_client ? s.last_client + ' isn\'t connected' : 'Pair your phone'),
        why || el('div', {class: 'lede'}, s.last_client ? 'Open Mai An on the phone with Companion Sync on: it finds this Mac by itself. A new phone pairs with this PIN:' : 'On the phone: Settings → Companion & Sync → Find Mac, then enter'),
        why ? el('div', {class: 'small mute', style: 'margin-top:12px'}, 'A new phone pairs with this PIN:') : null,
        el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
        el('div', {class: 'small mute'}, 'Or by hand: ', el('span', {class: 'mono'}, s.ips.length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network')),
        qrPair(s)),
      el('div', {class: 'btns'}, btn('New PIN', () => post('/api/rotate-pin'), 'ghost'))));
  }
  const lib = h && h.library, L = s.library;
  const tracks = lib ? lib.tracks : (L.known ? L.tracks : null);
  const week = Date.now() - 7 * 864e5;
  const sentW = s.sent.filter(x => x.at > week).length, recvW = s.received.filter(x => x.at > week).length;
  const tile = (href, ic, label, value, unit, d) => el('a', {class: 'tile', href: '#' + href}, el('div', {class: 'l'}, icon(ic), label), el('div', {class: 'v'}, value, unit ? el('small', {}, unit) : null), d ? el('div', {class: 'd'}, d) : null);
  fill('homeTiles',
    tile('phone', 'note', 'On the phone', tracks == null ? '—' : compact(tracks), 'tracks', lib && lib.seconds ? dur(lib.seconds) + ' of music' : (tracks == null ? 'Connect the phone to see it' : null)),
    tile('playlists', 'list', 'Playlists', L.known ? String(L.playlists.filter(p => !p.deleting).length) : '—', null, L.pending ? L.pending + (L.pending === 1 ? ' edit' : ' edits') + ' waiting for the phone' : L.known ? 'Edit them here' : 'Shared when the phone connects'),
    tile('phone', 'wave', 'Analysed', lib && lib.tracks ? Math.round(lib.analysed / lib.tracks * 100) + '%' : '—', null, lib && lib.tracks ? compact(lib.tracks - lib.analysed) + ' still to analyse' : s.cached_tracks + ' in this Mac\'s cache'),
    tile('transfers', 'send', 'This week', String(sentW + recvW), 'tracks moved', sentW + ' to the phone · ' + recvW + ' from it'));
  renderNow(s);
}

function quiet() {
  const none = $('nowCard').hidden;
  $('statusGrid').hidden = none;
  $('quiet').hidden = !none;
}

function renderNow(s) {
  const live = app.live;
  const items = movingItems(s);
  const waitingN = s.pending.filter(t => !s.streaming[t.id]).length;
  if (waitingN) items.push(item('out', 'clock', waitingN + ' track' + (waitingN === 1 ? '' : 's') + ' waiting for the phone', linked(s) ? 'On their way to the phone now' : live ? 'It picks them up on its next check' : 'Sent when the phone connects', btn('View', () => go('transfers'), 'ghost')));
  if (s.library.pending && !linked(s)) items.push(item('', 'list', s.library.pending + ' playlist edit' + (s.library.pending === 1 ? '' : 's') + ' waiting', linked(s) ? 'Reaching the phone now' : live ? 'Applied on the phone\'s next check' : 'Applied when the phone connects', btn('View', () => go('playlists'), 'ghost')));
  fill('now', el('div', {class: 'list'}, items));
  $('nowCard').hidden = !items.length;
  quiet();
}

export function initHome() {}
''';
