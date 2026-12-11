/// Listening module (`/js/pages/listening.js`), Companion 3.3 step 1d; a
/// section at the end of Home since 4.2.0 (`#home/listening`).
///
/// What you've listened to, from the Mac's copy of the phone's play history
/// (`GET /api/library/stats`), so it works while the phone is away: time per
/// day/week/month, top artists, albums, tracks and genres, played through vs
/// skipped, when in the day and week you listen, and the library's make-up
/// (formats, bitrates, lossless share, growth).
const uiPageListeningJs = r'''
import {app} from '/js/state.js';
import {$, get, el, on, dur, fill, btn, secHead, stateBox, compact, go} from '/js/core.js';
import {morphKids} from '/js/morph.js';
import {coverArt, artistArt} from '/js/covers.js';

const RANGES = [[7, '7 days'], [30, '30 days'], [90, '90 days'], [0, 'All time']];
const LS = {days: 7, data: null, key: '', busy: false, err: null, at: 0};
const onPage = () => document.body.dataset.page === 'home';
const two = n => String(n).padStart(2, '0');
const dayKey = d => d.getFullYear() + '-' + two(d.getMonth() + 1) + '-' + two(d.getDate());
const plays = n => n + ' play' + (n === 1 ? '' : 's');

export function renderListening(s) {
  const lib = s.library || {};
  // Nothing to show until the phone has shared its library with this Mac.
  $('sec-listening').hidden = !lib.known;
  if (!lib.known) return;
  drawRange();
  // Refetch when the range changes, after a sync brought new plays, or once a minute.
  const key = [LS.days, lib.rev, lib.seq, lib.plays, lib.at].join('|');
  if ((key !== LS.key || Date.now() - LS.at > 60000) && !LS.busy) load(key);
  else if (!LS.data && !LS.busy) draw();
}

function drawRange() {
  fill('lsRange', el('div', {class: 'seg', role: 'tablist', 'aria-label': 'Range'}, RANGES.map(([d, label]) =>
    el('button', {class: LS.days === d ? 'on' : '', role: 'tab', 'aria-selected': String(LS.days === d),
      onclick: () => { if (LS.days !== d) { LS.days = d; LS.data = null; renderListening(app.S); } }}, label))));
}

async function load(key) {
  LS.busy = true;
  if (!LS.data) draw();
  try {
    LS.data = await get('/api/library/stats?days=' + LS.days);
    LS.err = null;
  } catch (e) {
    LS.err = e;
  }
  LS.busy = false;
  LS.key = key;
  LS.at = Date.now();
  if (onPage()) draw();
}

function draw() {
  const st = LS.data, body = $('lsBody');
  const S = app.S || {}, who = (S.library && S.library.device) || S.last_client || (app.live && app.live.name) || 'your phone';
  $('lsSub').textContent = 'What you’ve played on ' + who + '. Kept on this computer, so it’s here while the phone is away.';
  if (LS.err && !st) {
    body.replaceChildren(stateBox('error', 'Couldn’t read the play history', String(LS.err.message || LS.err),
      btn('Try again', () => { LS.key = ''; renderListening(app.S); })));
    return;
  }
  if (!st) { body.replaceChildren(stateBox('loading', 'Reading the play history…', null)); return; }
  const parts = [];
  const lib = st.library || {};
  if (!lib.tracks && !st.plays) {
    body.replaceChildren(stateBox('empty', 'Nothing here yet',
      'Once your phone has synced its library with this computer, what you listen to shows up here.'));
    return;
  }
  if (!st.plays) {
    parts.push(el('section', {class: 'sec'}, stateBox('empty', 'Nothing played ' + (LS.days ? 'in the last ' + LS.days + ' days' : 'yet'),
      LS.days ? 'Try a longer range, or play something on the phone.' : 'Plays on the phone show up here after its next sync.',
      LS.days ? btn('All time', () => { LS.days = 0; LS.data = null; renderListening(app.S); }) : null)));
  } else {
    parts.push(summary(st), timeChart(st), tops(st), when(st));
  }
  parts.push(library(lib));
  // Patched in place: new plays change a few numbers and bars, not the
  // whole section.
  morphKids(body, ...parts.filter(Boolean));
}

// ── Summary ──

function delta(now, before, unit) {
  if (before == null || !LS.days) return null;
  if (!before) return now ? el('span', {class: 'tiny mute'}, 'nothing the ' + LS.days + ' days before') : null;
  const pct = Math.round((now - before) / before * 100);
  if (Math.abs(pct) < 3) return el('span', {class: 'tiny mute'}, 'about the same as the ' + LS.days + ' days before');
  return el('span', {class: 'tiny ' + (pct > 0 ? 'up' : 'mute')}, (pct > 0 ? '▲ ' : '▼ ') + Math.abs(pct) + '% vs the ' + LS.days + ' days before');
}

function summary(st) {
  const tried = st.listens + st.skips;
  const through = tried ? Math.round(st.listens / tried * 100) : 0;
  const prev = st.prev || {};
  const tile = (value, label, extra) => el('div', {class: 'card ls-tile'},
    el('div', {class: 'big num'}, value), el('div', {class: 'small mute'}, label), extra || null);
  const span = LS.days ? 'in the last ' + LS.days + ' days'
    : st.first ? 'since ' + new Date(st.first * 1000).toLocaleDateString([], {month: 'short', year: 'numeric'}) : 'in all';
  return el('section', {class: 'sec ls-sum'},
    tile(dur(st.seconds) || '0 min', 'listened ' + span, delta(st.seconds, prev.seconds)),
    tile(compact(st.listens), 'tracks played through', delta(st.listens, prev.listens)),
    tile(tried ? through + '%' : '—', 'played through, not skipped',
      tried ? el('div', {class: 'ls-split', title: st.listens + ' played through · ' + st.skips + ' skipped', 'aria-label': through + '% played through'},
        el('i', {style: 'width:' + through + '%'}), el('b', {style: 'width:' + (100 - through) + '%'})) : null,
      ),
    tile(compact(st.tracksPlayed || 0), 'different tracks', el('span', {class: 'tiny mute'}, 'by ' + compact(st.artistsPlayed || 0) + ' artist' + (st.artistsPlayed === 1 ? '' : 's'))));
}

// ── Time listened ──

/// Buckets the per-day rows by day (7/30), week (90) or month (all time),
/// empty buckets included, oldest first.
function buckets(st) {
  const by = new Map((st.perDay || []).map(d => [d.day, d]));
  const out = [];
  if (LS.days && LS.days <= 30) {
    for (let i = LS.days - 1; i >= 0; i--) {
      const d = new Date(Date.now() - i * 864e5), k = dayKey(d), v = by.get(k) || {};
      // 30 days: a date every week, counting back from today.
      out.push({s: v.s || 0, n: v.n || 0, label: LS.days === 7 ? d.toLocaleDateString([], {weekday: 'short'}) : i % 7 === 0 ? d.toLocaleDateString([], {day: 'numeric', month: 'short'}) : '',
        tip: d.toLocaleDateString([], {weekday: 'long', day: 'numeric', month: 'long'})});
    }
    return out;
  }
  if (LS.days) {
    // Weeks, Monday first.
    const today = new Date(); today.setHours(0, 0, 0, 0);
    const mon = new Date(today); mon.setDate(today.getDate() - ((today.getDay() + 6) % 7));
    const weeks = Math.ceil(LS.days / 7);
    for (let w = weeks - 1; w >= 0; w--) {
      const start = new Date(mon); start.setDate(mon.getDate() - w * 7);
      let s = 0, n = 0;
      for (let i = 0; i < 7; i++) {
        const d = new Date(start); d.setDate(start.getDate() + i);
        const v = by.get(dayKey(d)); if (v) { s += v.s; n += v.n; }
      }
      out.push({s, n, label: w % 3 === 0 ? start.toLocaleDateString([], {day: 'numeric', month: 'short'}) : '',
        tip: 'Week of ' + start.toLocaleDateString([], {day: 'numeric', month: 'long'})});
    }
    return out;
  }
  // All time: months from the first play.
  const months = new Map();
  for (const d of st.perDay || []) {
    const m = d.day.slice(0, 7), v = months.get(m) || {s: 0, n: 0};
    v.s += d.s; v.n += d.n; months.set(m, v);
  }
  const keys = [...months.keys()].sort();
  if (!keys.length) return out;
  let [y, m] = keys[0].split('-').map(Number);
  const now = new Date(), endY = now.getFullYear(), endM = now.getMonth() + 1;
  const total = (endY - y) * 12 + endM - m + 1;
  for (let i = 0; i < total; i++) {
    const k = y + '-' + two(m), v = months.get(k) || {s: 0, n: 0}, d = new Date(y, m - 1, 1);
    out.push({s: v.s, n: v.n, label: m === 1 || i === 0 || total <= 12 ? d.toLocaleDateString([], {month: 'short', ...(m === 1 || i === 0 ? {year: '2-digit'} : {})}) : '',
      tip: d.toLocaleDateString([], {month: 'long', year: 'numeric'})});
    if (++m > 12) { m = 1; y++; }
  }
  return out;
}

const tipEl = () => $('lsTip') || document.body.appendChild(el('div', {id: 'lsTip', class: 'chart-tip', role: 'tooltip', hidden: true}));
function tipOn(bar, lines) {
  // Through on(): when the page patches this bar in place, the kept bar
  // shows the new lines.
  const show = function () {
    const bar = this;
    const t = tipEl();
    t.replaceChildren(...lines.map((l, i) => el('div', {class: i ? 'small' : ''}, l)));
    t.hidden = false;
    const r = bar.getBoundingClientRect();
    t.style.left = Math.min(window.innerWidth - t.offsetWidth - 8, Math.max(8, r.left + r.width / 2 - t.offsetWidth / 2)) + 'px';
    t.style.top = Math.max(8, r.top - t.offsetHeight - 8) + 'px';
  };
  on(bar, 'mouseenter', show);
  on(bar, 'focus', show);
  for (const ev of ['mouseleave', 'blur']) on(bar, ev, () => { tipEl().hidden = true; });
}

/// A one-series bar chart: [rows] {value, label, lines[]}; [fmt] the y-axis label.
function bars(rows, fmt, {height = 150, cls = ''} = {}) {
  const max = Math.max(1, ...rows.map(r => r.value));
  const chart = el('div', {class: 'ls-bars' + (cls ? ' ' + cls : ''), style: '--h:' + height + 'px'});
  chart.append(el('div', {class: 'ls-max tiny mute'}, fmt(max)));
  const plot = el('div', {class: 'ls-plot' + (rows.length <= 12 ? ' few' : '')});
  for (const r of rows) {
    const col = el('div', {class: 'ls-col', tabindex: '0', 'aria-label': r.lines.join(', ')},
      el('i', {class: r.value ? '' : 'zero', style: 'height:' + (r.value ? Math.max(2, r.value / max * 100) : 0) + '%'}));
    tipOn(col, r.lines);
    plot.append(col);
  }
  chart.append(plot, el('div', {class: 'ls-labels'}, rows.map(r => el('span', {}, r.label || ''))));
  return chart;
}

function timeChart(st) {
  const b = buckets(st);
  const unit = LS.days && LS.days <= 30 ? 'day' : LS.days ? 'week' : 'month';
  const avg = b.length ? b.reduce((a, x) => a + x.s, 0) / b.length : 0;
  return el('section', {class: 'sec'}, secHead('Time listened', 'Per ' + unit + (avg ? '; ' + (dur(Math.round(avg)) || 'under a minute') + ' a ' + unit + ' on average' : '') + '.'),
    el('div', {class: 'card'}, bars(b.map(x => ({value: x.s, label: x.label,
      lines: [x.tip, (dur(x.s) || 'Nothing') + (x.n ? ' · ' + x.n + ' played through' : '')]})), v => dur(v) || '')));
}

// ── Tops ──

function rankList(rows, {row, empty}) {
  if (!rows.length) return el('div', {class: 'small mute', style: 'padding:8px 0'}, empty);
  const max = Math.max(1, ...rows.map(r => r.n || 0));
  return el('ol', {class: 'ls-rank'}, rows.map((r, i) => {
    const li = row(r, i);
    li.prepend(el('span', {class: 'ls-n num tiny mute'}, String(i + 1)));
    li.style.setProperty('--w', Math.round((r.n || 0) / max * 100) + '%');
    return li;
  }));
}

const stat = r => el('span', {class: 'tiny mute num ls-stat'}, plays(r.n) + (r.s ? ' · ' + dur(r.s) : ''));

function tops(st) {
  const canPlay = () => app.canDo('play_paths');
  const tracks = st.topTracks || [];
  const playTop = canPlay() && tracks.length ? btn('Play these', () => app.playPaths(tracks.map(t => t.p), 0, 'your top tracks'), 'ghost', 'play') : null;
  const card = (title, list, ...actions) => el('div', {class: 'card ls-top'},
    el('div', {class: 'head'}, el('h2', {}, title), actions.length ? el('div', {class: 'right'}, ...actions) : null), list);
  const open = (k, v) => () => app.setFilter(k, v);
  return el('section', {class: 'sec'}, secHead('Most played', 'By tracks played through, then time. Click one to see it in the Library.'),
    el('div', {class: 'ls-grid two'},
      card('Artists', rankList(st.topArtists || [], {empty: 'No artists yet.', row: r =>
        el('li', {class: 'lnkrow', tabindex: '0', onclick: open('artist', r.name), title: 'Show ' + r.name + ' in the Library'},
          artistArt(r.name, {size: 32}), el('span', {class: 'grow ell'}, r.name), stat(r))})),
      card('Albums', rankList(st.topAlbums || [], {empty: 'No albums yet.', row: r =>
        el('li', {class: 'lnkrow', tabindex: '0', onclick: open('album', r.name), title: 'Show ' + r.name + ' in the Library'},
          coverArt(r.p, {seed: r.name + ' ' + r.artist, size: 32, round: 5}),
          el('span', {class: 'grow ell'}, el('div', {class: 'ell'}, r.name), el('div', {class: 'tiny mute ell'}, r.artist)), stat(r))})),
      card('Tracks', rankList(tracks, {empty: 'No tracks yet.', row: (r, i) =>
        el('li', {class: 'lnkrow', tabindex: '0', title: canPlay() ? 'Double-click to play' : '',
          onclick: open('artist', r.a), ondblclick: canPlay() ? () => app.playPaths(tracks.map(t => t.p), i, 'your top tracks') : null},
          coverArt(r.p, {seed: (r.al || '') + ' ' + (r.a || ''), size: 32, round: 5}),
          el('span', {class: 'grow ell'}, el('div', {class: 'ell'}, r.t || r.p.split('/').pop()), el('div', {class: 'tiny mute ell'}, r.a || '')), stat(r))}), playTop),
      card('Genres', rankList(st.topGenres || [], {empty: 'No genre tags on what you played.', row: r =>
        el('li', {class: 'lnkrow', tabindex: '0', onclick: open('genre', r.name), title: 'Show ' + r.name + ' in the Library'},
          el('span', {class: 'grow ell'}, r.name), stat(r))}))));
}

// ── When you listen ──

function when(st) {
  const hours = st.hours || [], wd = st.weekdays || [];
  if (!hours.some(Boolean)) return null;
  const peak = hours.indexOf(Math.max(...hours));
  const part = peak < 5 ? 'late at night' : peak < 12 ? 'in the morning' : peak < 17 ? 'in the afternoon' : peak < 21 ? 'in the evening' : 'at night';
  const fmtH = h => new Date(2000, 0, 1, h).toLocaleTimeString([], {hour: 'numeric'});
  const names = [...Array(7)].map((_, i) => new Date(2024, 0, 1 + i)); // 1 Jan 2024 was a Monday
  const topDay = wd.indexOf(Math.max(...wd));
  return el('section', {class: 'sec'}, secHead('When you listen', 'Mostly ' + part + ', and most on ' + names[topDay].toLocaleDateString([], {weekday: 'long'}) + 's. Counts tracks played through.'),
    el('div', {class: 'ls-grid'},
      el('div', {class: 'card'}, el('div', {class: 'head'}, el('h2', {}, 'Time of day')),
        bars(hours.map((n, h) => ({value: n, label: h % 6 === 0 ? fmtH(h) : '', lines: [fmtH(h) + '–' + fmtH((h + 1) % 24), plays(n)]})), v => String(v), {height: 110})),
      el('div', {class: 'card'}, el('div', {class: 'head'}, el('h2', {}, 'Day of the week')),
        bars(wd.map((n, i) => ({value: n, label: names[i].toLocaleDateString([], {weekday: 'short'}), lines: [names[i].toLocaleDateString([], {weekday: 'long'}), plays(n)]})), v => String(v), {height: 110, cls: 'wide'}))));
}

// ── The library ──

function meterRows(entries, total, label) {
  const max = Math.max(1, ...entries.map(e => e[1]));
  return el('div', {class: 'ls-meters'}, entries.map(([k, n]) => el('div', {class: 'ls-meter', title: n.toLocaleString() + ' tracks · ' + Math.round(n / total * 100) + '%'},
    el('span', {class: 'small ell'}, label(k)), el('div', {class: 'bar'}, el('i', {style: 'width:' + (n / max * 100) + '%'})),
    el('span', {class: 'tiny mute num'}, n.toLocaleString()))));
}

function library(lib) {
  if (!lib || !lib.tracks) return null;
  const formats = Object.entries(lib.formats || {}).sort((a, b) => b[1] - a[1]);
  const shown = formats.slice(0, 6);
  const rest = formats.slice(6).reduce((a, e) => a + e[1], 0);
  if (rest) shown.push(['other formats', rest]);
  const order = ['hi-res', 'lossless', '256+', '192–255', '<192'];
  const bandLabel = {'hi-res': 'Hi-res (1400+ kbps)', lossless: 'CD lossless (700+)', '256+': '256–699 kbps', '192–255': '192–255 kbps', '<192': 'Under 192 kbps'};
  const bands = order.filter(k => lib.bitrates && lib.bitrates[k]).map(k => [k, lib.bitrates[k]]);
  const share = Math.round(lib.lossless / lib.tracks * 100);
  const added = (lib.added || []);
  const growth = added.length > 1 ? el('div', {class: 'card'}, el('div', {class: 'head'}, el('h2', {}, 'Added per month'),
      el('div', {class: 'sub'}, added.reduce((a, m) => a + m.n, 0).toLocaleString() + ' tracks in the last ' + added.length + ' months')),
    bars(added.map((m, i) => {
      const d = new Date(+m.month.slice(0, 4), +m.month.slice(5) - 1, 1);
      return {value: m.n, label: i === 0 || d.getMonth() === 0 || (added.length <= 12) ? d.toLocaleDateString([], {month: 'short', ...(i === 0 || d.getMonth() === 0 ? {year: '2-digit'} : {})}) : '',
        lines: [d.toLocaleDateString([], {month: 'long', year: 'numeric'}), m.n.toLocaleString() + ' tracks added']};
    }), v => String(v), {height: 110})) : null;
  return el('section', {class: 'sec', id: 'sec-library'}, secHead('Your library', lib.tracks.toLocaleString() + ' tracks · ' + share + '% lossless', btn('Open Library', () => go('library'), 'ghost', 'arrow')),
    el('div', {class: 'ls-grid'},
      el('div', {class: 'card'}, el('div', {class: 'head'}, el('h2', {}, 'Formats')), meterRows(shown, lib.tracks, k => k === 'other' ? 'Unknown' : k === 'other formats' ? 'Other' : k.toUpperCase())),
      bands.length ? el('div', {class: 'card'}, el('div', {class: 'head'}, el('h2', {}, 'Bitrate')), meterRows(bands, lib.tracks, k => bandLabel[k] || k)) : null),
    growth);
}

export function initListening() {}
''';
