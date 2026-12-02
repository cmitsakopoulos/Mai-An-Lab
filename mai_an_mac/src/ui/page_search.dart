/// Search page module (`/js/pages/search.js`): Local mirror, Qobuz, Deezer, and Soulseek (Phase B6).
const uiPageSearchJs = r'''
import {app} from '/js/state.js';
import {
  $, get, el, icon, size, mmss, nTracks, fill, badge, btn, empty, notice,
  item, more, toast, go,
} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {confirmAction, openSheet} from '/js/components.js';

const SR = {
  source: 'local', // 'local' | 'qobuz' | 'deezer' | 'soulseek'
  q: '',
  mediaFilter: 'all', // 'all' | 'track' | 'album' | 'artist'
  quality: 'cd',
  localRows: [],
  onlineItems: [],
  onlineError: null,
  onlineStage: '',
  // Active streamed search call
  searchId: null,
  searchUnsub: null,
  // Soulseek state + streaming results
  slskState: null,
  slskResponses: [],
  slskLosslessOnly: false,
  slskFreeSlotOnly: false,
  slskSubId: null,
  slskSubUnsub: null,
  lastLive: false,
};

let localTimer = null;

function uid(prefix) {
  return prefix + '_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 7);
}

export function renderSearch(s) {
  const canOnline = rpcCan(s, 'search.online');
  if (canOnline && !SR.lastLive) {
    SR.slskState = null;
  }
  SR.lastLive = canOnline;

  for (const b of $('searchTabs').children) {
    b.classList.toggle('on', b.dataset.src === SR.source);
  }

  if (SR.source === 'soulseek' && rpcCan(s, 'downloads.subscribe') && !SR.slskSubId) {
    startSoulseekSub();
  } else if (SR.source !== 'soulseek' && SR.slskSubId) {
    stopSoulseekSub();
  }

  drawSearch(s);
}

export function searchOnline(query, source = 'qobuz') {
  SR.source = source;
  SR.q = query || '';
  SR.onlineError = null;
  if ($('searchQ')) $('searchQ').value = SR.q;
  if (document.body.dataset.page !== 'search') go('search');
  else if (app.S) renderSearch(app.S);
  if (SR.q.trim() && rpcCan(app.S, 'search.online')) {
    runOnlineSearch();
  }
}

export function leaveSearch() {
  stopActiveSearch();
  stopSoulseekSub();
}

async function startSoulseekSub() {
  if (SR.slskSubId || !app.events) return;
  try {
    const res = await rpcCall('downloads.subscribe', {}, {timeoutMs: 8000});
    if (!res || !res.sub) return;
    if (res.state && res.state.soulseek) SR.slskState = res.state.soulseek;
    if (res.state && res.state.defaultQuality) SR.quality = res.state.defaultQuality;
    if (document.body.dataset.page !== 'search' || SR.source !== 'soulseek') {
      rpcCancel(res.sub).catch(() => {});
      return;
    }
    SR.slskSubId = res.sub;
    SR.slskSubUnsub = app.events.onRpcEvent(SR.slskSubId, data => {
      if (data && data.soulseek) {
        SR.slskState = data.soulseek;
        if (document.body.dataset.page === 'search' && SR.source === 'soulseek') {
          drawSearch(app.S);
        }
      }
    });
    drawSearch(app.S);
  } catch (_) {}
}

function stopSoulseekSub() {
  const id = SR.slskSubId;
  SR.slskSubId = null;
  if (SR.slskSubUnsub) { SR.slskSubUnsub(); SR.slskSubUnsub = null; }
  if (id) rpcCancel(id).catch(() => {});
}

function stopActiveSearch() {
  const id = SR.searchId;
  SR.searchId = null;
  if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
  if (id) rpcCancel(id).catch(() => {});
}

async function runLocalSearch(q) {
  const trimmed = q.trim();
  if (!trimmed) {
    SR.localRows = [];
    drawSearch(app.S);
    return;
  }
  const r = await get('/api/library/search?q=' + encodeURIComponent(trimmed)).catch(() => null);
  if (SR.q.trim() !== trimmed) return;
  SR.localRows = (r && r.tracks) || [];
  drawSearch(app.S);
}

async function runOnlineSearch() {
  const q = SR.q.trim();
  if (!q) return;
  stopActiveSearch();
  const id = uid('srch');
  SR.searchId = id;
  SR.onlineItems = [];
  SR.onlineError = null;
  SR.onlineStage = 'Searching ' + SR.source + '…';

  if (app.events) {
    SR.searchUnsub = app.events.onRpcEvent(id, ev => {
      if (SR.searchId !== id || !ev) return;
      if (ev.kind === 'progress') {
        SR.onlineStage = [ev.stage, ev.detail].filter(Boolean).join(' · ');
        drawSearch(app.S);
      } else if (ev.kind === 'items' && Array.isArray(ev.items)) {
        SR.onlineItems = SR.onlineItems.concat(ev.items);
        drawSearch(app.S);
      }
    });
  }
  drawSearch(app.S);

  const types = SR.mediaFilter === 'all' ? ['track', 'album', 'artist'] : [SR.mediaFilter];
  try {
    const res = await rpcCall('search.online', {
      query: q,
      source: SR.source,
      mediaTypes: types,
      limit: 50,
    }, {timeoutMs: 60000, id});
    if (SR.searchId === id) {
      SR.onlineItems = (res && res.items) || SR.onlineItems;
      SR.onlineError = (res && res.error) || null;
      SR.onlineStage = '';
    }
  } catch (e) {
    if (e.code === 'cancelled') {
      SR.onlineStage = '';
      toast('Search stopped');
    } else {
      SR.onlineError = e.message || 'Online search failed';
      SR.onlineStage = '';
    }
  } finally {
    if (SR.searchId === id) {
      SR.searchId = null;
      if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
      drawSearch(app.S);
    }
  }
}

async function runSoulseekSearch() {
  const q = SR.q.trim();
  if (!q) return;

  // Parity rule: going online requires confirmation when offline.
  if (!SR.slskState || !SR.slskState.connected) {
    const ok = await confirmAction('soulseek.connect', {
      fallback: {
        title: 'Go online on Soulseek?',
        message: 'Connects your phone to the Soulseek network. The phone enforces the VPN check and keeps its foreground notification visible.',
        confirm: 'Go online',
        cancel: 'Cancel',
      },
    });
    if (!ok) return;
  }

  stopActiveSearch();
  const id = uid('slsk');
  SR.searchId = id;
  SR.slskResponses = [];
  SR.onlineError = null;
  SR.onlineStage = 'Listening for Soulseek peers…';

  if (app.events) {
    SR.searchUnsub = app.events.onRpcEvent(id, ev => {
      if (SR.searchId !== id || !ev) return;
      if (ev.kind === 'peer' && ev.response) {
        SR.slskResponses.push(ev.response);
        drawSearch(app.S);
      } else if (ev.kind === 'error') {
        SR.onlineError = ev.message || 'Soulseek search error';
        drawSearch(app.S);
      }
    });
  }
  drawSearch(app.S);

  try {
    const res = await rpcCall('soulseek.search', {query: q}, {timeoutMs: 55000, id});
    if (res && res.soulseek) SR.slskState = res.soulseek;
    if (SR.searchId === id) SR.onlineStage = '';
  } catch (e) {
    if (e.code === 'cancelled') {
      SR.onlineStage = '';
      toast('Soulseek search stopped');
    } else {
      SR.onlineError = e.message || 'Soulseek search blocked or failed';
      SR.onlineStage = '';
      toast(SR.onlineError, {tone: 'bad'});
    }
  } finally {
    if (SR.searchId === id) {
      SR.searchId = null;
      if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
      drawSearch(app.S);
    }
  }
}

async function enqueueOnline(items, label) {
  try {
    const res = await rpcCall('downloads.enqueue', {items, qualityTier: SR.quality}, {timeoutMs: 12000});
    toast('Queued ' + (label || nTracks(res.queued || items.length)) + ' on the phone (' + SR.quality.toUpperCase() + ')', {tone: 'ok'});
  } catch (e) {
    toast(e.message || 'Could not queue download', {tone: 'bad'});
  }
}

async function openAlbumSheet(album) {
  const title = album.ui_title || album.title || album.name || 'Album';
  const sheet = openSheet({
    title,
    subtitle: [album.ui_subtitle || album.artist, (album.source || SR.source).toUpperCase()].filter(Boolean).join(' · '),
    width: 'min(540px, 95vw)',
    body: el('div', {class: 'empty'}, icon('disc'), el('b', {}, 'Loading album tracks…')),
    actions: [
      btn('Close', () => sheet.close(), 'ghost'),
      btn('Download full album', () => enqueueOnline([album], '“' + title + '”'), 'primary', 'down'),
    ],
  });
  try {
    const res = await rpcCall('search.album_tracks', {source: album.source || SR.source, albumId: String(album.id)}, {timeoutMs: 20000});
    const tracks = (res && res.items) || [];
    if (!tracks.length) {
      sheet.setBody(empty('disc', 'No tracks returned', 'Try downloading the full album directly.'));
      return;
    }
    sheet.setBody(el('div', {class: 'list'}, tracks.map(t =>
      item('', 'note', t.ui_title || t.title || t.name || 'Track',
        [t.ui_subtitle || t.artist, t.duration ? mmss(t.duration) : null].filter(Boolean).join(' · '),
        btn('Download', () => enqueueOnline([t], '“' + (t.ui_title || t.name || 'track') + '”'), 'ghost', 'down')),
    )));
  } catch (e) {
    sheet.setBody(notice('bad', 'alert', e.message || 'Could not load album tracks'));
  }
}

async function openArtistAlbumsSheet(artist) {
  const name = artist.ui_title || artist.name || 'Artist';
  const sheet = openSheet({
    title: name,
    subtitle: 'Albums on ' + (artist.source || SR.source).toUpperCase(),
    width: 'min(540px, 95vw)',
    body: el('div', {class: 'empty'}, icon('user'), el('b', {}, 'Loading artist discography…')),
    actions: [btn('Close', () => sheet.close(), 'ghost')],
  });
  try {
    const res = await rpcCall('search.artist_albums', {source: artist.source || SR.source, artistId: String(artist.id)}, {timeoutMs: 20000});
    const albums = ((res && res.items) || []).filter(x => x.media_type === 'album');
    if (!albums.length) {
      sheet.setBody(empty('disc', 'No albums found', ''));
      return;
    }
    sheet.setBody(el('div', {class: 'list'}, albums.map(a =>
      item('', 'disc', a.ui_title || a.name || 'Album', a.ui_subtitle || a.artist || '',
        btn('Tracks', () => { sheet.close(); openAlbumSheet(a); }, 'ghost'),
        btn('Download', () => enqueueOnline([a], '“' + (a.ui_title || a.name || 'album') + '”'), 'primary', 'down')),
    )));
  } catch (e) {
    sheet.setBody(notice('bad', 'alert', e.message || 'Could not load artist albums'));
  }
}

async function soulseekToggle(goOnline) {
  if (goOnline) {
    const ok = await confirmAction('soulseek.connect', {
      fallback: {
        title: 'Go online on Soulseek?',
        message: 'Connects your phone to the Soulseek network. The phone enforces the VPN check and keeps its foreground notification visible.',
        confirm: 'Go online',
        cancel: 'Cancel',
      },
    });
    if (!ok) return;
    try {
      SR.slskState = await rpcCall('soulseek.connect', {}, {timeoutMs: 25000});
      toast('Soulseek is online through your phone VPN', {tone: 'ok'});
    } catch (e) {
      toast(e.message || 'Soulseek refused connection', {tone: 'bad'});
    }
  } else {
    try {
      SR.slskState = await rpcCall('soulseek.disconnect', {}, {timeoutMs: 12000});
      toast('Soulseek disconnected');
    } catch (e) {
      toast(e.message || 'Could not disconnect Soulseek', {tone: 'bad'});
    }
  }
  drawSearch(app.S);
}

async function soulseekDownloadFiles(username, files, label) {
  try {
    const res = await rpcCall('soulseek.download', {username, files}, {timeoutMs: 25000});
    if (res && res.soulseek) SR.slskState = res.soulseek;
    toast('Queued ' + (label || nTracks(res.queued || files.length)) + ' from ' + username, {tone: 'ok'});
    drawSearch(app.S);
  } catch (e) {
    toast(e.message || 'Soulseek download refused', {tone: 'bad'});
  }
}

function drawSearch(s) {
  const src = SR.source;
  const searching = !!SR.searchId;

  // Update controls bar visibility
  $('searchMediaType').hidden = !(src === 'qobuz' || src === 'deezer');
  $('searchQuality').hidden = !(src === 'qobuz' || src === 'deezer');
  $('searchGo').hidden = src === 'local' || searching;
  $('searchStop').hidden = !searching;
  $('searchQ').placeholder = src === 'local'
    ? 'Instant search across this Mac\'s library mirror…'
    : 'Search ' + src.charAt(0).toUpperCase() + src.slice(1) + ' on the phone…';

  // Local mirror search
  if (src === 'local') {
    if (!s || !s.library || !s.library.known) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'Library mirror is empty', 'Connect the phone once so this Mac copies its catalogue.')));
      return;
    }
    if (!SR.q.trim()) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'Search your library', 'Instant search over ' + s.library.tracks.toLocaleString() + ' tracks copied from the phone.')));
      return;
    }
    if (!SR.localRows.length) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'No local tracks match', 'Try Qobuz, Deezer, or Soulseek above.')));
      return;
    }
    const paths = SR.localRows.map(t => t.p);
    fill('searchBody', el('div', {class: 'card'},
      el('div', {class: 'head'},
        el('h2', {}, nTracks(SR.localRows.length) + ' in library'),
        el('div', {class: 'right'},
          btn('Play all', () => app.playPaths(paths, 0, 'search results'), 'primary', 'play'),
        ),
      ),
      el('div', {class: 'list'}, SR.localRows.slice(0, 120).map((t, i) =>
        item('', 'note', t.t || t.p.split('/').pop(),
          [t.a, t.al, t.f ? t.f.toUpperCase() : null, t.d ? mmss(t.d) : null].filter(Boolean).join(' · '),
          btn('Play', () => app.playPaths(paths, i, '“' + (t.t || 'Track') + '”'), 'ghost', 'play'),
          more(b => [
            ...app.queueItems([t.p], '“' + (t.t || 'It') + '”'),
            {label: 'Add to playlist…', icon: 'addpl', run: () => app.addToPlaylist(b, [t.p], '“' + (t.t || 'It') + '”')},
            {label: 'Edit tags…', icon: 'file', disabled: !rpcCan(app.S, 'meta.apply'), run: () => app.openTrackTagEditor([t.p])},
          ], 'More for ' + (t.t || 'track'))),
      )),
    ));
    return;
  }

  // Phone-backed online search (Qobuz / Deezer)
  if (src === 'qobuz' || src === 'deezer') {
    if (!rpcCan(s, 'search.online')) {
      fill('searchBody', el('div', {class: 'card'}, empty('search', 'Phone is offline', 'Connect the phone (or turn on Stay reachable) to search ' + src + ' and queue downloads.')));
      return;
    }
    const kids = [];
    if (SR.onlineStage) {
      kids.push(el('div', {class: 'card', style: 'margin-bottom:14px'},
        el('div', {class: 'row between'},
          el('span', {class: 'small strong'}, SR.onlineStage),
          btn('Cancel', stopActiveSearch, 'ghost danger'),
        ),
        el('div', {class: 'bar blue indet', style: 'margin-top:8px'}, el('i', {})),
      ));
    }
    if (SR.onlineError) {
      kids.push(notice('bad', 'alert', SR.onlineError));
    }
    const visible = SR.onlineItems.filter(it => {
      const mt = it.media_type || 'track';
      if (mt === 'load_more_artist' || mt === 'search_exhausted') return false;
      return SR.mediaFilter === 'all' || mt === SR.mediaFilter;
    });
    if (!visible.length && !searching) {
      kids.push(el('div', {class: 'card'}, empty('search',
        SR.q.trim() ? 'No results on ' + src : 'Search ' + src.charAt(0).toUpperCase() + src.slice(1),
        SR.q.trim() ? 'Try another query or check your account in Settings → Phone.' : 'Press Enter or click Search. Downloads enter the phone\'s queue and show on Transfers.')));
    } else if (visible.length) {
      kids.push(el('div', {class: 'card'},
        el('div', {class: 'head'},
          el('h2', {}, visible.length + ' result' + (visible.length === 1 ? '' : 's')),
          el('div', {class: 'right'}, btn('View Transfers', () => go('transfers'), 'ghost', 'arrow')),
        ),
        el('div', {class: 'list'}, visible.map(it => {
          const mt = it.media_type || 'track';
          const title = it.ui_title || it.title || it.name || 'Unknown';
          const sub = [it.ui_subtitle || it.artist, mt.toUpperCase(), it.duration ? mmss(it.duration) : null, it.quality_badge || null].filter(Boolean).join(' · ');
          const acts = [];
          if (mt === 'album') acts.push(btn('Tracks', () => openAlbumSheet(it), 'ghost'));
          if (mt === 'artist') acts.push(btn('Albums', () => openArtistAlbumsSheet(it), 'ghost'));
          if (mt === 'track' || mt === 'album') {
            acts.push(btn('Download', () => enqueueOnline([it], '“' + title + '”'), 'primary', 'down'));
          }
          return item('', mt === 'album' ? 'disc' : mt === 'artist' ? 'user' : 'note', title, sub, ...acts);
        })),
      ));
    }
    fill('searchBody', ...kids);
    return;
  }

  // Soulseek (parity rule: phone enforces VPN gate + loud notification)
  if (!rpcCan(s, 'soulseek.state')) {
    fill('searchBody', el('div', {class: 'card'}, empty('search', 'Phone is offline', 'Connect the phone to control Soulseek and search peers.')));
    return;
  }
  const st = SR.slskState || {phase: 'offline', connected: false, enabled: false};
  const phaseTone = st.phase === 'online' ? 'acc' : st.phase === 'draining' || st.phase === 'connecting' ? 'warn' : '';
  const phaseLabel = {
    online: 'Soulseek is online through your phone VPN',
    connecting: 'Connecting to Soulseek through your phone VPN…',
    draining: 'Soulseek is draining active downloads before going offline',
    offline: st.enabled ? 'Soulseek is offline' : 'Soulseek is turned off in Phone Settings',
  }[st.phase] || 'Soulseek: ' + st.phase;

  const banner = notice(phaseTone, st.connected ? 'wave' : 'lock',
    el('div', {},
      el('b', {}, phaseLabel),
      el('div', {class: 'tiny mute'}, st.note || 'The phone enforces the VPN check and keeps its foreground notification visible while online. Peer chat stays on the phone.'),
    ),
    st.connected
      ? btn('Go offline', () => soulseekToggle(false), 'danger')
      : btn('Go online', () => soulseekToggle(true), 'primary'),
  );

  const kids = [banner];
  if (SR.onlineStage) {
    kids.push(el('div', {class: 'card', style: 'margin-top:12px'},
      el('div', {class: 'row between'},
        el('span', {class: 'small strong'}, SR.onlineStage + ' (' + SR.slskResponses.length + ' peers)'),
        btn('Stop search', stopActiveSearch, 'ghost danger'),
      ),
      el('div', {class: 'bar blue indet', style: 'margin-top:8px'}, el('i', {})),
    ));
  }
  if (SR.onlineError) {
    kids.push(el('div', {style: 'margin-top:12px'}, notice('bad', 'alert', SR.onlineError)));
  }

  // Filter toggles for peer results
  const flatFiles = [];
  for (const r of SR.slskResponses) {
    if (SR.slskFreeSlotOnly && !r.hasFreeUploadSlot) continue;
    for (const f of (r.files || [])) {
      if (SR.slskLosslessOnly && !f.isLossless) continue;
      flatFiles.push({peer: r, file: f});
    }
  }

  const filterRow = el('div', {class: 'row', style: 'margin:12px 0;flex-wrap:wrap'},
    el('label', {class: 'row small', style: 'gap:8px;cursor:pointer'},
      el('span', {class: 'switch'}, el('input', {type: 'checkbox', checked: SR.slskLosslessOnly ? true : null, onchange: e => { SR.slskLosslessOnly = e.target.checked; drawSearch(app.S); }}), el('span', {})),
      'Lossless only',
    ),
    el('label', {class: 'row small', style: 'gap:8px;cursor:pointer'},
      el('span', {class: 'switch'}, el('input', {type: 'checkbox', checked: SR.slskFreeSlotOnly ? true : null, onchange: e => { SR.slskFreeSlotOnly = e.target.checked; drawSearch(app.S); }}), el('span', {})),
      'Free upload slot only',
    ),
    el('span', {class: 'grow'}),
    btn('Transfers (' + ((st.activeCount || 0) + (st.waitingCount || 0)) + ')', () => go('transfers'), 'ghost'),
  );

  if (!flatFiles.length && !searching) {
    kids.push(el('div', {class: 'card', style: 'margin-top:12px'}, filterRow,
      empty('search', SR.q.trim() ? 'No matching Soulseek files yet' : 'Search the Soulseek network',
        'Type an artist, album, or track and press Enter. Results stream live from peers.')));
  } else if (flatFiles.length) {
    kids.push(el('div', {class: 'card', style: 'margin-top:12px'}, filterRow,
      el('div', {class: 'head'}, el('h2', {}, flatFiles.length + ' file' + (flatFiles.length === 1 ? '' : 's') + ' from ' + SR.slskResponses.length + ' peers')),
      el('div', {class: 'list'}, flatFiles.slice(0, 150).map(({peer, file}) => {
        const specs = [
          file.extension ? file.extension.toUpperCase() : null,
          file.bitDepth && file.sampleRate ? file.bitDepth + 'bit/' + Math.round(file.sampleRate / 1000) + 'kHz' : (file.bitRate ? file.bitRate + ' kbps' : null),
          size(file.size),
          peer.username,
          peer.hasFreeUploadSlot ? 'free slot' : 'queue ' + peer.queueLength,
        ].filter(Boolean).join(' · ');
        const folderFiles = (peer.files || []).filter(x => x.folder === file.folder);
        return item(file.isLossless ? 'ok' : '', 'note', file.basename || file.filename, specs,
          folderFiles.length > 1 ? btn('Folder (' + folderFiles.length + ')', () => soulseekDownloadFiles(peer.username, folderFiles, folderFiles.length + ' files'), 'ghost') : null,
          btn('Download', () => soulseekDownloadFiles(peer.username, [file], '“' + (file.basename || 'file') + '”'), 'primary', 'down'));
      })),
    ));
  }

  fill('searchBody', ...kids);
}

function submitSearch() {
  if (SR.source === 'local') runLocalSearch(SR.q);
  else if (SR.source === 'soulseek') runSoulseekSearch();
  else runOnlineSearch();
}

export function initSearch() {
  $('searchTabs').addEventListener('click', e => {
    const src = e.target.dataset && e.target.dataset.src;
    if (!src || src === SR.source) return;
    stopActiveSearch();
    SR.source = src;
    SR.onlineError = null;
    SR.onlineStage = '';
    if (src === 'local') runLocalSearch(SR.q);
    if (app.S) renderSearch(app.S);
  });
  $('searchQ').addEventListener('input', e => {
    SR.q = e.target.value;
    if (SR.source === 'local') {
      clearTimeout(localTimer);
      localTimer = setTimeout(() => runLocalSearch(SR.q), 140);
    }
  });
  $('searchQ').addEventListener('keydown', e => {
    if (e.key === 'Enter') { e.preventDefault(); submitSearch(); }
  });
  $('searchGo').addEventListener('click', submitSearch);
  $('searchStop').addEventListener('click', stopActiveSearch);
  $('searchMediaType').addEventListener('change', e => {
    SR.mediaFilter = e.target.value;
    if (app.S) drawSearch(app.S);
  });
  $('searchQuality').addEventListener('change', e => {
    SR.quality = e.target.value;
  });
}
''';
