/// Playlists & Smart Playlists page module (`/js/pages/playlists.js`).
const uiPagePlaylistsJs = r'''
import {app} from '/js/state.js';
import {
  $, post, get, el, icon, compact, agoMs, dur, mmss, day, nTracks, fill, badge,
  empty, notice, item, btn, go, swatch, SWATCHES, openMenu, openPicker, closeMenu,
  showPop, more, popper, linked, notify,
} from '/js/core.js';
import {confirmAction, openSheet} from '/js/components.js';
import {mosaic} from '/js/covers.js';
import {sharePlaylist} from '/js/friends.js';

let plSel = null, plData = null, plKey = '', plFilter = '', plSearch = '', plResults = [], plDrag = null;
let plPicked = new Set(), plAnchor = null, plUndo = null, plSub = '';
let plMode = 'grid', plTileQ = '', plTileSort = 'name', plGridSig = '';
let plAddMode = '', plAddCount = 10;

const PL_SORTS = [
  {v: 'name', label: 'Name (A–Z)'},
  {v: 'tracks', label: 'Most tracks'},
  {v: 'seconds', label: 'Longest'},
  {v: 'smart', label: 'Smart first'},
];

const SMART = {walk: 'Seed walk', mostPlayed: 'Most played', recentlyAdded: 'Recently added', recentlyPlayed: 'Recently played', neverPlayed: 'Never played', genre: 'Genre'};
const SMART_BLURB = {walk: 'Songs that flow on from one song. Made once; edit it freely afterwards.', mostPlayed: 'Your most listened songs. Updates itself.', recentlyAdded: 'The newest songs in the library. Updates itself.', recentlyPlayed: 'What you listened to lately. Updates itself.', neverPlayed: 'Songs not listened to yet. Updates itself.', genre: 'The newest songs of one genre. Updates itself.'};
const isLive = sm => !!(sm && sm.kind && sm.kind !== 'walk');

export function addToPlaylist(anchor, paths, what) {
  const L = app.S && app.S.library;
  paths = [...new Set(paths.filter(Boolean))];
  if (!L || !L.known) { notify('The phone hasn\'t shared its playlists yet'); return; }
  if (!paths.length) return;
  const label = what || nTracks(paths.length);
  openPicker(anchor, {
    placeholder: paths.length === 1 ? 'Add to which playlist?' : 'Add ' + nTracks(paths.length) + ' to…',
    items: L.playlists.filter(p => !p.deleting && !isLive(p.smart)).map(p => ({
      label: p.name, sub: p.count, swatch: p.color || '#FF9F0A', disabled: p.new,
      title: p.new ? 'Waiting for the phone to create it' : null,
      run: () => op({op: 'add', playlist: p.id, paths}, label + ' → ' + p.name),
    })),
    empty: 'No playlists yet',
    create: q => ({label: 'New playlist “' + q + '”', icon: 'plus', run: () => op({op: 'create', name: q, color: SWATCHES[0], paths}, 'Made “' + q + '” with ' + label)}),
    foot: [{label: 'New playlist…', icon: 'plus', run: () => newPlaylistPop(anchor, paths)}],
  });
}

export function newPlaylistPop(anchor, paths, then) {
  closeMenu();
  paths = paths || [];
  let color = SWATCHES[0];
  const name = el('input', {type: 'text', placeholder: 'Playlist name', maxlength: '200', 'aria-label': 'Playlist name'});
  const sws = el('div', {class: 'sws'}, SWATCHES.map(c => el('button', {type: 'button', class: c === color ? 'on' : '', title: c, 'aria-label': 'Colour ' + c, style: '--c:' + c, onclick: e => { color = c; for (const x of sws.children) x.classList.toggle('on', x === e.currentTarget); name.focus(); }})));
  const create = async () => {
    const n = name.value.trim(); if (!n) { name.focus(); return; }
    const r = await op({op: 'create', name: n, color, paths}, paths.length ? 'Made “' + n + '” with ' + nTracks(paths.length) : 'Made “' + n + '”');
    if (r._ok) { closeMenu(); if (then) then(r); }
  };
  name.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); create(); } });
  const pop = el('div', {class: 'menu-pop form', role: 'dialog', 'aria-label': 'New playlist'},
    el('div', {class: 'small strong'}, paths.length ? 'New playlist with ' + nTracks(paths.length) : 'New playlist'),
    name, sws,
    el('div', {class: 'btns'}, btn('Create', create, 'primary'), btn('Cancel', () => closeMenu(true), 'ghost')),
    el('div', {class: 'tiny mute'}, 'Made on the phone ' + (app.S && linked(app.S) ? 'right away.' : 'when it next checks in.')));
  showPop(pop, anchor, true);
  name.focus();
}

export function renderPlaylists(s, targetId) {
  const live = app.live;
  const L = s.library;
  $('plNew').disabled = !L.known;
  fill('plEmpty', L.known ? null : el('div', {class: 'card'}, empty('list', 'No playlists yet',
    'When a phone syncs with this computer, its playlists appear here and you can edit them.')));
  $('plSub').textContent = L.known ? L.playlists.length + ' playlists · ' + compact(L.tracks) + ' tracks · synced ' + agoMs(L.at) : 'Your playlists, edited from this computer.';
  const banners = [];
  if (L.pending && !linked(s)) banners.push(notice('acc', 'clock', el('span', {}, el('b', {}, L.pending + ' edit' + (L.pending === 1 ? '' : 's') + ' waiting for the phone'), linked(s) ? live.name + ' is live: it applies them right away.' : live ? live.name + ' applies them on its next check, within seconds.' : 'They apply when the phone next connects. Nothing is lost if this computer restarts.')));
  if (L.failures.length) banners.push(notice('bad', 'alert', el('span', {}, el('b', {}, 'The phone refused ' + (L.failures.length === 1 ? 'an edit' : L.failures.length + ' edits')), L.failures.map(f => f.error).join(' · ')), btn('Dismiss', () => post('/api/library/dismiss'), 'ghost')));
  fill('plBanners', banners);
  if (!L.known) {
    $('plMain').hidden = true;
    if ($('plTilesWrap')) $('plTilesWrap').hidden = true;
    if ($('plBackGrid')) $('plBackGrid').hidden = true;
    return;
  }
  const sub = targetId != null ? targetId : (app.sub && app.sub.startsWith('playlists/') ? app.sub.slice('playlists/'.length) : '');
  // `#library/playlists/<id>` (from Home / omnibar) opens that playlist directly;
  // `#library/playlists` explicitly opens the tiled playlist grid.
  if (targetId === '') {
    plMode = 'grid';
  } else if (sub && sub !== plSub && L.playlists.some(p => String(p.id) === sub)) {
    plSel = sub; plKey = ''; plPicked.clear(); plMode = 'detail';
  }
  plSub = sub;
  if (plSel != null && !L.playlists.some(p => String(p.id) === String(plSel))) {
    const was = plData && L.playlists.find(p => p.name === plData.name);
    plSel = was ? was.id : (L.playlists[0] ? L.playlists[0].id : null);
    if (plSel == null) plMode = 'grid';
  }
  if (plMode === 'grid') {
    $('plMain').hidden = true;
    if ($('plBackGrid')) $('plBackGrid').hidden = true;
    if ($('plTilesWrap')) $('plTilesWrap').hidden = false;
    drawPlaylistGrid(L);
    return;
  }
  if ($('plTilesWrap')) $('plTilesWrap').hidden = true;
  if ($('plBackGrid')) $('plBackGrid').hidden = false;
  $('plMain').hidden = false;
  if (plSel == null && L.playlists.length) plSel = L.playlists[0].id;
  const q = plFilter.toLowerCase();
  fill('plRows', L.playlists.filter(p => !q || String(p.name).toLowerCase().includes(q)).map(p => el('div', {class: 'pl-row' + (String(p.id) === String(plSel) ? ' on' : '') + (p.deleting ? ' deleting' : ''), onclick: () => { plSel = p.id; plKey = ''; plPicked.clear(); plAnchor = null; plUndo = null; app.render(app.S); }},
    mosaic(p.art || [], {color: p.color || '#FF9F0A', size: 34, cls: 'pl-mini', glyph: p.smart ? 'spark' : 'note'}), el('div', {class: 't'}, el('b', {}, p.name), el('small', {}, (p.smart ? (SMART[p.smart.kind] || 'Smart') + ' · ' : '') + p.count + ' track' + (p.count === 1 ? '' : 's') + (p.seconds ? ' · ' + dur(p.seconds) : ''))),
    p.waiting ? badge(p.new ? 'New' : 'Edited', 'acc') : null)));
  if (!L.playlists.length) { fill('plDetail', empty('list', 'No playlists on the phone', 'Make one here and it appears on the phone.')); return; }
  const key = plSel + '|' + L.rev + '|' + L.at + '|' + L.pending + '|' + L.playlists.length;
  if (key !== plKey && !plDrag) {
    plKey = key;
    get('/api/library/playlist?id=' + encodeURIComponent(plSel)).then(d => { if (d && !d.error) { plData = d; drawPlaylist(); } });
  }
}

function drawPlaylistGrid(L) {
  const sp = $('plTileSort');
  if (sp) {
    const sDef = PL_SORTS.find(x => x.v === plTileSort) || PL_SORTS[0];
    const lbl = 'Sort: ' + sDef.label;
    if (sp.dataset.psig !== lbl) {
      sp.dataset.psig = lbl;
      sp.replaceChildren(el('span', {class: 'ell'}, lbl), el('span', {class: 'chev'}));
    }
  }
  const q = plTileQ.trim().toLowerCase();
  const list = L.playlists.filter(p => !q || String(p.name || '').toLowerCase().includes(q));
  list.sort((a, b) => {
    if (plTileSort === 'tracks') return (b.count || 0) - (a.count || 0) || String(a.name || '').localeCompare(String(b.name || ''));
    if (plTileSort === 'seconds') return (b.seconds || 0) - (a.seconds || 0) || String(a.name || '').localeCompare(String(b.name || ''));
    if (plTileSort === 'smart') return (b.smart ? 1 : 0) - (a.smart ? 1 : 0) || String(a.name || '').localeCompare(String(b.name || ''));
    return String(a.name || '').localeCompare(String(b.name || ''));
  });
  if ($('plTileCount')) $('plTileCount').textContent = list.length + ' playlist' + (list.length === 1 ? '' : 's');
  const sig = JSON.stringify([plTileSort, plTileQ, app.canDo('play_paths'), list.map(p => [p.id, p.name, p.color, p.count, p.seconds, p.waiting, p.deleting, !!(p.smart)])]);
  if (sig === plGridSig) return;
  plGridSig = sig;
  const grid = $('plGrid');
  if (!grid) return;
  if (!list.length) {
    grid.replaceChildren(el('div', {class: 'card', style: 'grid-column:1/-1'}, empty('list', L.playlists.length ? 'No matching playlists' : 'No playlists on the phone', L.playlists.length ? 'Clear the filter or create a new playlist.' : 'Create one here and it syncs to the phone.')));
    return;
  }
  const canPlay = app.canDo('play_paths');
  grid.replaceChildren(...list.map((p, idx) => {
    const open = () => {
      plSel = p.id; plKey = ''; plPicked.clear(); plAnchor = null; plUndo = null; plMode = 'detail';
      app.sub = 'playlists/' + p.id;
      history.replaceState(null, '', '#library/playlists/' + p.id);
      if (app.S) renderPlaylists(app.S, String(p.id));
    };
    const play = async e => {
      e.stopPropagation();
      const d = await get('/api/library/playlist?id=' + encodeURIComponent(p.id)).catch(() => null);
      const paths = d && d.tracks ? d.tracks.filter(t => !t.missing).map(t => t.p) : [];
      if (!paths.length) { notify('Nothing in “' + p.name + '” to play'); return; }
      app.playPaths(paths, 0, '“' + p.name + '”');
    };
    const art = el('div', {class: 'lib-tile-art'},
      mosaic(p.art || [], {color: p.color || '#FF9F0A', glyph: p.smart ? 'spark' : 'note'}),
      p.smart ? el('span', {class: 'lib-tile-badge'}, SMART[p.smart.kind] || 'Smart') : null,
      canPlay && p.count && !p.new && !p.deleting
        ? el('button', {type: 'button', class: 'lib-tile-play', title: 'Play ' + p.name, 'aria-label': 'Play ' + p.name, onclick: play}, icon('play'))
        : null);
    const stats = [
      el('span', {class: 'lib-stat acc'}, nTracks(p.count || 0)),
      p.seconds ? el('span', {class: 'lib-stat'}, dur(p.seconds)) : null,
      p.waiting ? el('span', {class: 'lib-stat ok'}, p.new ? 'New' : 'Edited') : null,
    ].filter(Boolean);
    const card = el('div', {
      class: 'lib-tile anim', tabindex: '0', role: 'button',
      onclick: open,
      onkeydown: e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); open(); } },
    }, art, el('div', {class: 'lib-tile-body'},
      el('div', {},
        el('div', {class: 'lib-tile-head'}, el('div', {class: 'lib-tile-title ell'}, p.name), el('span', {class: 'tiny mute'}, '→')),
        el('div', {class: 'lib-tile-sub ell'}, p.smart ? (SMART_BLURB[p.smart.kind] || 'Smart playlist') : 'Plain playlist')),
      el('div', {class: 'lib-stats'}, ...stats)));
    card.style.setProperty('--i', String(idx));
    return card;
  }));
}

function drawPlaylist() {
  const p = plData; if (!p) return;
  const ro = p.new || p.deleting, sm = p.smart, fixed = ro || isLive(sm);
  const name = el('div', {class: 'pl-name', contenteditable: ro ? null : 'plaintext-only', spellcheck: 'false', title: ro ? '' : 'Click to rename'}, p.name);
  const commit = () => { const n = name.textContent.trim(); if (n && n !== p.name) op({op: 'rename', playlist: p.id, name: n}); else name.textContent = p.name; };
  name.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); name.blur(); } if (e.key === 'Escape') { name.textContent = p.name; name.blur(); } });
  name.addEventListener('blur', () => { if (!ro) commit(); });
  // The phone's cover: up to four album covers, or the colour when none has art.
  // The colour stays editable from the swatch in the corner.
  const cover = mosaic(p.tracks || [], {color: p.color || '#FF9F0A', cls: 'pl-cover', glyph: sm ? 'spark' : 'note'});
  if (!ro) {
    const ci = el('input', {type: 'color', value: (p.color || '#FF9F0A').toLowerCase(), title: 'Change the colour'});
    ci.addEventListener('change', e => op({op: 'color', playlist: p.id, color: e.target.value.toUpperCase()}));
    const dot = el('label', {class: 'pl-color', title: 'Change the colour'}, ci);
    dot.style.background = p.color || '#FF9F0A';
    cover.append(dot);
  }
  const tracks = p.tracks || [];
  const head = el('div', {class: 'pl-head'}, cover, el('div', {class: 'grow'}, name,
    el('div', {class: 'small mute'}, tracks.length + ' track' + (tracks.length === 1 ? '' : 's') + (p.seconds ? ' · ' + dur(p.seconds) : '') + (p.created ? ' · made ' + day(p.created * 1000) : '')),
    sm ? el('div', {class: 'pl-rule small'}, icon('spark'), el('span', {}, smartLine(sm))) : null,
    p.missing ? el('div', {class: 'tiny mute'}, p.missing + ' song' + (p.missing === 1 ? ' is' : 's are') + ' no longer in the phone\'s library') : null,
    el('div', {class: 'btns', style: 'margin-top:6px'}, p.new ? badge('Waiting for the phone to create it', 'acc') : null, p.deleting ? badge('Being deleted', 'bad') : null, p.waiting && p.waiting.length && !p.new && !p.deleting ? badge(p.waiting.length + ' edit' + (p.waiting.length === 1 ? '' : 's') + ' waiting', 'acc') : null)),
    el('div', {class: 'btns'}, p.waiting && p.waiting.length ? btn('Undo edits', () => undoEdits(p), 'ghost', 'undo') : null,
      app.canDo('play_paths') && tracks.some(t => !t.missing) ? btn('Play', () => app.playPaths(tracks.filter(t => !t.missing).map(t => t.p), 0, '“' + p.name + '”'), 'primary', 'play') : null,
      app.canDo('play_paths') && tracks.some(t => !t.missing) ? btn('Shuffle', () => { const ps = tracks.filter(t => !t.missing).map(t => t.p); for (let i = ps.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [ps[i], ps[j]] = [ps[j], ps[i]]; } app.playPaths(ps, 0, '“' + p.name + '” shuffled'); }, 'ghost', 'shuffle') : null,
      sm && !ro ? btn(sm.kind === 'walk' ? 'Walk' : 'Rule', e => openMenu(e.currentTarget, ruleItems(p, e.currentTarget)), 'ghost', 'spark') : null,
      more(b => [...app.queueItems(tracks.filter(t => !t.missing).map(t => t.p), 'the playlist'),
        fixed || tracks.length < 2 ? null : {label: 'Sort by…', icon: 'sort', run: () => openMenu(b, sortItems(p))},
        '-',
        {label: 'Duplicate', icon: 'copy', disabled: ro, run: () => op({op: 'duplicate', playlist: p.id}, 'Duplicating')},
        {label: 'Copy into a new playlist…', icon: 'addpl', disabled: !tracks.length, run: () => newPlaylistPop(b, tracks.filter(t => !t.missing).map(t => t.p))},
        {label: 'Export as M3U', icon: 'file', disabled: !tracks.some(t => !t.missing), run: () => exportM3u(p)},
        !ro && app.S?.friends?.can_send ? {label: 'Share with friends…', icon: 'send', run: () => sharePlaylist(p.id, p.name)} : null,
        p.missing && !ro ? {label: 'Remove ' + p.missing + ' missing song' + (p.missing === 1 ? '' : 's'), icon: 'x', run: () => op({op: 'remove_missing', playlist: p.id}, 'Removing missing songs')} : null, '-',
        ro ? null : {label: 'Delete playlist…', icon: 'trash', danger: true, run: async () => {
          const ok = await confirmAction('playlist.delete', {
            vars: {name: p.name},
            fallback: {title: 'Delete playlist?', message: 'Delete "' + p.name + '" from the phone? The tracks stay in the library.', confirm: 'Delete', cancel: 'Cancel', danger: true},
          });
          if (ok) op({op: 'delete', playlist: p.id});
        }}], 'Playlist actions')));
  let body;
  const trackPaths = new Set(tracks.map(t => t.p));
  for (const x of [...plPicked]) if (!trackPaths.has(x)) plPicked.delete(x);
  if (fixed) plPicked.clear();

  const undoBar = plUndo && String(plUndo.playlist) === String(p.id)
    ? notice('acc', 'undo',
      el('div', {}, el('b', {}, plUndo.label)),
      btn('Undo', async () => {
        const u = plUndo;
        plUndo = null;
        await op({op: 'add', playlist: u.playlist, paths: u.removed}, 'Restored ' + nTracks(u.removed.length));
        if (u.prevOrder && u.prevOrder.length) {
          await op({op: 'order', playlist: u.playlist, paths: u.prevOrder});
        }
        drawPlaylist();
      }, 'primary', 'undo'),
      btn('Dismiss', () => { plUndo = null; drawPlaylist(); }, 'ghost'))
    : null;

  let bulkBar = null;
  if (!fixed && plPicked.size) {
    const pickedList = tracks.filter(t => plPicked.has(t.p)).map(t => t.p);
    const restList = tracks.filter(t => !plPicked.has(t.p)).map(t => t.p);
    bulkBar = el('div', {class: 'notice acc', style: 'margin-bottom:10px;align-items:center'},
      icon('check'),
      el('div', {class: 'grow'}, el('b', {}, nTracks(pickedList.length) + ' selected')),
      el('div', {class: 'btns'},
        btn('Move to top', () => {
          const next = [...pickedList, ...restList];
          plPicked.clear();
          op({op: 'order', playlist: p.id, paths: next}, 'Moved to top');
        }, 'ghost', 'up'),
        btn('Move to bottom', () => {
          const next = [...restList, ...pickedList];
          plPicked.clear();
          op({op: 'order', playlist: p.id, paths: next}, 'Moved to bottom');
        }, 'ghost', 'down'),
        btn('Remove ' + pickedList.length, async () => {
          const prevOrder = tracks.map(t => t.p);
          plUndo = {playlist: p.id, removed: pickedList, prevOrder, label: 'Removed ' + nTracks(pickedList.length) + ' from “' + p.name + '”'};
          plPicked.clear();
          for (const rp of pickedList) {
            await op({op: 'remove', playlist: p.id, path: rp});
          }
          notify('Removed ' + nTracks(pickedList.length));
          drawPlaylist();
        }, 'danger', 'trash'),
        btn('Clear', () => { plPicked.clear(); drawPlaylist(); }, 'ghost'),
      ),
    );
  }

  if (!tracks.length) body = empty(sm ? 'spark' : 'note', isLive(sm) ? 'Nothing matches this rule yet' : 'This playlist is empty', fixed ? '' : 'Find tracks below to add them.');
  else {
    const tb = el('tbody');
    const allChecked = !fixed && tracks.length > 0 && tracks.every(t => plPicked.has(t.p));
    tracks.forEach((t, i) => {
      const livePaths = tracks.filter(x => !x.missing).map(x => x.p);
      const isPicked = plPicked.has(t.p);
      const tr = el('tr', {
        class: (isPicked ? 'sel ' : '') + (t.waiting ? 'waiting ' : '') + (t.missing ? 'missing' : '') + (app.NP && app.NP.path === t.p ? ' playing' : ''),
        draggable: fixed ? null : 'true',
        onclick: fixed ? null : e => {
          if (e.target.closest('button,input')) return;
          if (e.shiftKey && plAnchor != null) {
            const [a, b] = [Math.min(plAnchor, i), Math.max(plAnchor, i)];
            for (let k = a; k <= b; k++) plPicked.add(tracks[k].p);
            getSelection().removeAllRanges();
          } else if (e.metaKey || e.ctrlKey) {
            if (plPicked.has(t.p)) plPicked.delete(t.p); else plPicked.add(t.p);
            plAnchor = i;
          } else {
            return;
          }
          drawPlaylist();
        },
        ondblclick: t.missing ? null : () => app.playPaths(livePaths, Math.max(0, livePaths.indexOf(t.p)), '“' + p.name + '”'),
      },
        fixed ? null : el('td', {style: 'width:28px'}, el('input', {
          type: 'checkbox',
          checked: isPicked ? true : null,
          'aria-label': 'Select ' + (t.t || 'track'),
          onchange: e => {
            if (e.target.checked) plPicked.add(t.p); else plPicked.delete(t.p);
            plAnchor = i;
            drawPlaylist();
          },
        })),
        el('td', {class: 'i'}, fixed ? String(i + 1) : el('span', {class: 'handle', title: 'Drag to reorder'}, String(i + 1))),
        el('td', {}, el('b', {class: 'ell'}, t.t || (t.p || '').split('/').pop()), el('small', {class: 'ell'}, t.missing ? 'No longer in the library' : (t.a || 'Unknown artist'))),
        el('td', {class: 'mute ell'}, t.al || ''),
        el('td', {class: 'f'}, t.f ? el('span', {class: 'fmt'}, t.f) : null),
        el('td', {class: 'd'}, t.d ? mmss(t.d) : ''),
        el('td', {class: 'x'}, more(b => [t.missing ? null : app.playFromItem(livePaths, livePaths.indexOf(t.p), '“' + p.name + '”'), ...(t.missing ? [] : app.queueItems([t.p])),
          t.missing ? null : {label: 'Add to another playlist…', icon: 'addpl', run: () => addToPlaylist(b, [t.p], '“' + (t.t || 'It') + '”')},
          t.missing ? null : {label: 'Seed walk playlist from this…', icon: 'spark', run: () => smartPop(b, t)}, '-',
          fixed ? null : {label: 'Remove from the playlist', icon: 'x', danger: true, run: async () => {
            const prevOrder = tracks.map(x => x.p);
            plUndo = {playlist: p.id, removed: [t.p], prevOrder, label: 'Removed “' + (t.t || 'track') + '”'};
            await op({op: 'remove', playlist: p.id, path: t.p});
            drawPlaylist();
          }}], 'Actions for ' + (t.t || 'this track'))));
      if (!fixed) {
        tr.addEventListener('dragstart', e => { plDrag = i; tr.classList.add('drag'); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/x-maian-row', String(i)); });
        tr.addEventListener('dragend', () => { plDrag = null; tr.classList.remove('drag'); for (const r of tb.children) r.classList.remove('over'); });
        tr.addEventListener('dragover', e => { if (plDrag == null) return; e.preventDefault(); e.stopPropagation(); for (const r of tb.children) r.classList.toggle('over', r === tr); });
        tr.addEventListener('drop', e => {
          if (plDrag == null) return; e.preventDefault(); e.stopPropagation();
          const from = plDrag, to = i; plDrag = null;
          if (from === to) return drawPlaylist();
          const order = tracks.map(x => x.p); const [m] = order.splice(from, 1); order.splice(to, 0, m);
          const [mt] = tracks.splice(from, 1); tracks.splice(to, 0, mt);
          drawPlaylist();
          op({op: 'order', playlist: p.id, paths: order});
        });
      }
      tb.append(tr);
    });
    body = el('table', {class: 'tracks'}, el('thead', {}, el('tr', {},
      fixed ? null : el('th', {style: 'width:28px'}, el('input', {
        type: 'checkbox',
        checked: allChecked ? true : null,
        'aria-label': 'Select all tracks',
        onchange: e => { if (e.target.checked) tracks.forEach(x => plPicked.add(x.p)); else plPicked.clear(); drawPlaylist(); },
      })),
      el('th', {}, '#'), el('th', {}, 'Title'), el('th', {}, 'Album'), el('th', {}, ''), el('th', {style: 'text-align:right'}, 'Time'), el('th', {}))), tb);
  }
  fill('plDetail', head, undoBar, bulkBar, body, fixed ? null : addMore(p));
}

function ruleItems(p, b) {
  const sm = p.smart;
  return [
    isLive(sm)
      ? {label: 'Refresh now', icon: 'refresh', run: () => op({op: 'refresh', playlist: p.id}, 'Refreshing')}
      : {label: 'Rebuild the walk…', icon: 'refresh', run: async () => {
          const ok = await confirmAction('playlist.rebuild_walk', {
            vars: {seed: sm.seed_label || 'the seed'},
            fallback: {title: 'Rebuild walk playlist?', message: 'Walk again from ' + (sm.seed_label || 'the seed') + '? Songs you added, removed or moved are replaced.', confirm: 'Rebuild', cancel: 'Cancel'},
          });
          if (ok) op({op: 'refresh', playlist: p.id}, 'Rebuilding');
        }},
    {label: 'Size: ' + (sm.size || 25) + ' songs…', icon: 'list', run: () => openMenu(b, sizeItems(p))},
    '-',
    {label: 'Make it a plain playlist', icon: 'list', run: () => op({op: 'plain', playlist: p.id}, 'Now a plain playlist')},
  ];
}

/// The one place to grow a playlist: search the library, carry the walk on,
/// or walk on from the song that is last now.
function addMore(p) {
  const sm = p.smart;
  const tracks = p.tracks || [];
  const last = [...tracks].reverse().find(t => !t.missing);
  const modes = [
    {v: 'search', label: 'Search', icon: 'search'},
    sm && sm.kind === 'walk' && tracks.length ? {v: 'extend', label: 'Continue the walk', icon: 'arrow'} : null,
    last ? {v: 'last', label: 'Walk from the last song', icon: 'spark'} : null,
  ].filter(Boolean);
  if (!modes.some(m => m.v === plAddMode)) plAddMode = modes.length > 1 && sm && sm.kind === 'walk' ? 'extend' : 'search';
  const body = el('div', {class: 'add-body'});
  const seg = el('div', {class: 'seg add-seg', role: 'tablist'}, modes.map(m => el('button', {
    type: 'button', role: 'tab', class: m.v === plAddMode ? 'on' : '', 'aria-selected': m.v === plAddMode ? 'true' : 'false',
    onclick: () => { plAddMode = m.v; drawPlaylist(); },
  }, icon(m.icon), m.label)));
  if (plAddMode === 'search') body.append(searchBox(p));
  else {
    const extend = plAddMode === 'extend';
    const words = extend
      ? el('div', {class: 'small mute'}, 'Picks up where the walk from ', el('b', {}, sm.seed_label || 'its seed'), ' stopped. No song already here comes back.')
      : el('div', {class: 'small mute'}, 'A fresh walk from ', el('b', {}, (last.t || last.p.split('/').pop()) + (last.a ? ' · ' + last.a : '')), ', the last song now. To steer it, add a song by Search first, then walk from it.');
    const counts = el('div', {class: 'seg'}, [5, 10, 25].map(n => el('button', {
      type: 'button', class: n === plAddCount ? 'on' : '',
      onclick: () => { plAddCount = n; drawPlaylist(); },
    }, String(n))));
    const run = btn('Add ' + plAddCount + ' songs', () => op(
      extend ? {op: 'extend', playlist: p.id, count: plAddCount} : {op: 'extend', playlist: p.id, count: plAddCount, from: last.p},
      extend ? 'Walking ' + plAddCount + ' songs further' : 'Walking ' + plAddCount + ' songs on from “' + (last.t || 'the last song') + '”'), 'primary', extend ? 'arrow' : 'spark');
    body.append(words, el('div', {class: 'row', style: 'gap:10px;margin-top:10px;align-items:center'}, counts, run));
  }
  return el('div', {class: 'add'},
    el('div', {class: 'row between', style: 'gap:12px;margin-bottom:10px;flex-wrap:wrap'}, el('div', {class: 'small strong'}, 'Add more'), modes.length > 1 ? seg : null),
    body);
}

function searchBox(p) {
  const have = new Set((p.tracks || []).map(t => t.p));
  const input = el('input', {type: 'search', placeholder: 'Find tracks in the phone\'s library to add', value: plSearch});
  const res = el('div', {class: 'results'});
  const draw = () => {
    const fresh = plResults.filter(t => !have.has(t.p));
    res.replaceChildren(...(plSearch.trim() && !plResults.length ? [el('div', {class: 'small mute', style: 'padding:8px 4px'}, 'No tracks match.')] : []),
      ...(fresh.length > 1 ? [el('div', {class: 'row between', style: 'padding:4px'}, el('span', {class: 'tiny mute'}, fresh.length + ' found'), btn('Add all ' + fresh.length, () => op({op: 'add', playlist: p.id, paths: fresh.map(t => t.p)}), 'ghost', 'plus'))] : []),
      ...plResults.map(t => item('', 'note', t.t || t.p.split('/').pop(), [t.a, t.al, t.d ? mmss(t.d) : null].filter(Boolean).join(' · '),
        have.has(t.p) ? badge('In the playlist') : btn('Add', () => op({op: 'add', playlist: p.id, paths: [t.p]}), '', 'plus'),
        more(() => app.queueItems([t.p]), 'Queue ' + (t.t || 'this track')))));
  };
  let tm;
  input.addEventListener('input', () => { plSearch = input.value; clearTimeout(tm); tm = setTimeout(async () => { plResults = plSearch.trim() ? (await get('/api/library/search?q=' + encodeURIComponent(plSearch))).tracks : []; draw(); }, 180); });
  draw();
  setTimeout(() => { if (plSearch && document.activeElement === document.body) { input.focus(); input.setSelectionRange(input.value.length, input.value.length); } }, 0);
  return el('div', {}, input, res);
}

export async function op(body, done) {
  const r = await post('/api/library/op', body);
  if (r._ok) notify(r.applied ? (done || 'Saved') : (done ? done + ' · ' : '') + 'Asked of the phone' + (app.S && linked(app.S) ? ': it answers in a moment' : app.live ? ': it answers on its next check' : ': it answers when it connects'));
  plKey = '';
  return r;
}

async function undoEdits(p) {
  for (const id of p.waiting) await post('/api/library/cancel', {id});
  plKey = ''; notify('Edits taken back');
}

function smartLine(sm) {
  if (!sm) return '';
  if (sm.kind === 'walk') return 'Seed walk from ' + (sm.seed_label || 'a song') + (sm.focused ? ' · same genre' : '');
  if (sm.kind === 'genre') return (sm.genre || 'Genre') + ' · newest ' + (sm.size || 25) + ' · updates itself';
  return (SMART[sm.kind] || 'Smart') + ' · ' + (sm.size || 25) + ' songs · updates itself';
}

const SMART_ICON = {walk: 'spark', mostPlayed: 'repeat', recentlyAdded: 'plus', recentlyPlayed: 'clock', neverPlayed: 'note', genre: 'disc'};

/// New smart playlist, one step at a time: what fills it, where it starts
/// (a walk's song or a genre; the others skip this), then the details.
export function smartPop(anchor, seed) {
  closeMenu();
  let kind = seed ? 'walk' : null, size = 25, named = false, color = SWATCHES[3], focused = false;
  let seedPath = seed ? seed.p : null;
  let seedTitle = seed ? (seed.t || seed.p.split('/').pop()) + (seed.a ? ' · ' + seed.a : '') : '';
  let genre = '', allGenres = null;
  let step = seed ? 3 : 1;
  const name = el('input', {type: 'text', placeholder: 'Playlist name', maxlength: '200', 'aria-label': 'Playlist name'});
  name.addEventListener('input', () => { named = true; });
  name.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); create(); } });
  const suggest = () => {
    if (named) return;
    name.value = kind === 'walk' ? (seedTitle ? 'Walk from ' + seedTitle.split(' · ')[0] : '') : kind === 'genre' ? genre : SMART[kind] || '';
  };
  const needsSource = () => kind === 'walk' || kind === 'genre';
  const ready = () => kind && (kind !== 'walk' || seedPath) && (kind !== 'genre' || genre);

  const stepKind = () => el('div', {class: 'wiz-kinds'}, Object.keys(SMART).map(k => el('button', {
    type: 'button', class: 'wiz-kind' + (k === kind ? ' on' : ''),
    onclick: () => { kind = k; suggest(); step = needsSource() ? 2 : 3; draw(); },
  }, el('span', {class: 'wiz-ico'}, icon(SMART_ICON[k] || 'spark')),
    el('span', {class: 'grow'}, el('b', {}, SMART[k]), el('small', {}, SMART_BLURB[k])))));

  const pickSeed = (p, label) => { seedPath = p; seedTitle = label; suggest(); step = 3; draw(); };
  const songBtn = (t, tag) => el('button', {type: 'button', class: 'mi', onclick: () => pickSeed(t.p, (t.t || t.p.split('/').pop()) + (t.a ? ' · ' + t.a : ''))},
    icon(tag ? 'play' : 'note'), el('span', {class: 'grow ell'}, (t.t || t.p.split('/').pop()) + (t.a ? ' · ' + t.a : '')), tag ? el('span', {class: 'tiny mute'}, tag) : null);

  const stepSeed = () => {
    const find = el('input', {type: 'search', placeholder: 'Find the song it starts from…', 'aria-label': 'Seed song'});
    const res = el('div', {class: 'results', style: 'max-height:260px'});
    const np = app.NP && app.NP.path ? {p: app.NP.path, t: app.NP.title, a: app.NP.artist} : null;
    if (np) res.append(songBtn(np, 'Playing now'));
    let tm;
    find.addEventListener('input', () => { clearTimeout(tm); tm = setTimeout(async () => {
      const q = find.value.trim();
      const r = q ? (await get('/api/library/search?q=' + encodeURIComponent(q))).tracks : [];
      res.replaceChildren(...(q ? [] : np ? [songBtn(np, 'Playing now')] : []), ...r.slice(0, 30).map(t => songBtn(t)),
        ...(q && !r.length ? [el('div', {class: 'small mute', style: 'padding:8px 4px'}, 'No songs match.')] : []));
    }, 180); });
    setTimeout(() => find.focus(), 30);
    return [el('div', {class: 'small mute'}, 'The walk starts here and flows on, song by song, to what sounds closest.'),
      seedPath ? el('div', {class: 'small'}, 'Starts from: ', el('b', {}, seedTitle)) : null, find, res];
  };

  const stepGenre = () => {
    const filter = el('input', {type: 'search', placeholder: 'Filter genres…', 'aria-label': 'Genre'});
    const chips = el('div', {class: 'chips', style: 'max-height:280px;overflow:auto;margin-top:8px'});
    const drawChips = () => {
      const q = filter.value.trim().toLowerCase();
      if (allGenres == null) { chips.replaceChildren(el('div', {class: 'small mute'}, 'Loading genres…')); return; }
      const hits = allGenres.filter(g => !q || g.name.toLowerCase().includes(q)).slice(0, 60);
      chips.replaceChildren(...(hits.length ? hits.map(g => el('button', {
        type: 'button', class: 'pill' + (genre === g.name ? ' on' : ''),
        onclick: () => { genre = g.name; suggest(); step = 3; draw(); },
      }, g.name + ' (' + g.count + ')')) : [el('div', {class: 'small mute'}, allGenres.length ? 'No genre matches.' : 'No genres yet: enrich artist tags on the phone first.')]));
    };
    if (allGenres == null) get('/api/library/groups?by=genre').then(r => { allGenres = (r && r.groups) || []; drawChips(); }).catch(() => { allGenres = []; drawChips(); });
    filter.addEventListener('input', drawChips);
    drawChips();
    setTimeout(() => filter.focus(), 30);
    return [el('div', {class: 'small mute'}, 'The newest songs of the genre you pick.'), filter, chips];
  };

  const stepDetails = () => {
    const sizes = el('div', {class: 'seg'}, [10, 25, 50, 100].map(n => el('button', {
      type: 'button', class: n === size ? 'on' : '', onclick: e => { size = n; for (const x of sizes.children) x.classList.toggle('on', x === e.currentTarget); summary.textContent = sum(); },
    }, String(n))));
    const fc = el('input', {type: 'checkbox', checked: focused ? true : null, onchange: e => { focused = e.target.checked; summary.textContent = sum(); }});
    const sws = el('div', {class: 'sws'}, SWATCHES.map(c => el('button', {
      type: 'button', class: c === color ? 'on' : '', title: c, 'aria-label': 'Colour ' + c, style: '--c:' + c,
      onclick: e => { color = c; for (const x of sws.children) x.classList.toggle('on', x === e.currentTarget); },
    })));
    const sum = () => kind === 'walk'
      ? size + ' songs flowing on from ' + seedTitle + (focused ? ', staying in its genre' : '') + '. Made once: edit it freely, and add more from its page.'
      : kind === 'genre' ? 'The newest ' + size + ' songs of ' + genre + '. Updates itself.'
      : SMART[kind] + ': ' + size + ' songs. Updates itself.';
    const summary = el('div', {class: 'wiz-sum small'}, sum());
    suggest();
    setTimeout(() => { name.focus(); name.select(); }, 30);
    return [summary,
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Songs'), sizes),
      kind === 'walk' ? el('label', {class: 'small row', style: 'gap:8px;cursor:pointer'}, fc, 'Stay in its genre (off: it may drift into neighbouring sounds)') : null,
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Name'), name),
      el('div', {class: 'tag-field'}, el('label', {class: 'small strong'}, 'Colour'), sws)];
  };

  const create = async () => {
    if (!ready()) return;
    const n = name.value.trim(); if (!n) { name.focus(); return; }
    const rule = {kind, size};
    if (kind === 'walk') { rule.seed = seedPath; if (focused) rule.focused = true; }
    if (kind === 'genre') rule.genre = genre;
    const r = await op({op: 'smart', name: n, color, rule}, 'Making “' + n + '”');
    if (r._ok) { sheet.close(); plSel = r.op.id; plMode = 'detail'; plKey = ''; go('library/playlists/' + r.op.id); app.render(app.S); }
  };

  const back = () => { step = step === 3 && needsSource() ? 2 : 1; draw(); };
  const titles = {1: 'What fills it?', 2: kind === 'genre' ? 'Which genre?' : 'Which song does it start from?', 3: 'The details'};
  const draw = () => {
    const total = needsSource() || !kind ? 3 : 2;
    const at = step === 1 ? 1 : step === 2 ? 2 : total;
    sheet.setTitle('New smart playlist');
    sheet.setSubtitle('Step ' + at + ' of ' + total + ' · ' + (step === 2 ? (kind === 'genre' ? 'Which genre?' : 'Which song does it start from?') : titles[step]));
    sheet.setBody(el('div', {class: 'stack'}, ...(step === 1 ? [stepKind()] : step === 2 ? (kind === 'genre' ? stepGenre() : stepSeed()) : stepDetails())));
    sheet.setActions([
      step > 1 ? btn('Back', back, 'ghost') : btn('Cancel', () => sheet.close(), 'ghost'),
      step === 3 ? btn('Create', create, 'primary', 'spark') : null,
    ]);
  };
  const sheet = openSheet({title: 'New smart playlist', width: 'min(520px, 95vw)'});
  draw();
}

function importM3u() {
  const f = el('input', {type: 'file', accept: '.m3u,.m3u8,audio/x-mpegurl,audio/mpegurl', style: 'display:none'});
  f.addEventListener('change', async () => {
    const file = f.files && f.files[0]; f.remove();
    if (!file) return;
    const r = await post('/api/library/import_m3u', {name: file.name, text: await file.text()});
    if (r._ok) { notify('Imported ' + nTracks(r.matched) + (r.missed ? ', ' + r.missed + ' not on the phone' : '')); plSel = r.op.id; plMode = 'detail'; plKey = ''; go('library/playlists/' + r.op.id); app.render(app.S); }
  });
  document.body.append(f); f.click();
}

function exportM3u(p) {
  const lines = ['#EXTM3U', '#PLAYLIST:' + p.name];
  for (const t of (p.tracks || []).filter(t => !t.missing)) {
    lines.push('#EXTINF:' + Math.round(t.d || 0) + ',' + (t.a ? t.a + ' - ' : '') + (t.t || t.p.split('/').pop()), t.p);
  }
  const a = el('a', {href: URL.createObjectURL(new Blob([lines.join('\n') + '\n'], {type: 'audio/x-mpegurl'})), download: String(p.name).replace(/[\\/:*?"<>|]/g, '_') + '.m3u8'});
  document.body.append(a); a.click(); setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
}

function sortItems(p) {
  return [['title', 'Title', 'note'], ['artist', 'Artist', 'user'], ['album', 'Album', 'disc'], ['added', 'Date added', 'clock'], ['duration', 'Length', 'clock'], ['reverse', 'Reverse current order', 'sort']]
    .map(([by, label, ic]) => ({label, icon: ic, run: () => op({op: 'sort', playlist: p.id, by}, 'Sorted by ' + label.toLowerCase())}));
}

function sizeItems(p) {
  return [10, 25, 50, 100].map(n => ({
    label: n + ' songs' + ((p.smart.size || 25) === n ? '  ✓' : ''),
    icon: 'list',
    run: async () => {
      if (p.smart.kind === 'walk') {
        const ok = await confirmAction('playlist.resize_walk', {
          vars: {size: n},
          fallback: {title: 'Resize walk playlist?', message: 'Rebuild the walk at ' + n + ' songs? Your edits to it go.', confirm: 'Rebuild', cancel: 'Cancel'},
        });
        if (!ok) return;
      }
      op({op: 'refresh', playlist: p.id, size: n}, 'Resized to ' + n);
    },
  }));
}

export function initPlaylists() {
  $('plFilter').addEventListener('input', e => { plFilter = e.target.value; if (app.S) renderPlaylists(app.S); });
  if ($('plTileQ')) $('plTileQ').addEventListener('input', e => { plTileQ = e.target.value; if (app.S) renderPlaylists(app.S); });
  if ($('plTileSort')) {
    popper($('plTileSort'), b => openPicker(b, {
      placeholder: 'Sort playlists', empty: 'No such sort',
      items: PL_SORTS.map(x => ({label: x.label, on: plTileSort === x.v, run: () => { plTileSort = x.v; if (app.S) renderPlaylists(app.S); }})),
    }));
  }
  if ($('plBackGrid')) {
    $('plBackGrid').addEventListener('click', () => {
      plMode = 'grid';
      plSub = '';
      app.sub = 'playlists';
      history.replaceState(null, '', '#library/playlists');
      if (app.S) renderPlaylists(app.S, '');
    });
  }
  popper($('plNew'), b => openMenu(b, [
    {label: 'New playlist…', icon: 'plus', run: () => newPlaylistPop(b, [], r => { plSel = r.op.id; plMode = 'detail'; plKey = ''; app.render(app.S); })},
    {label: 'Smart playlist…', icon: 'spark', run: () => smartPop(b)},
    {label: 'Import M3U…', icon: 'file', run: () => importM3u()},
  ]));
}
''';
