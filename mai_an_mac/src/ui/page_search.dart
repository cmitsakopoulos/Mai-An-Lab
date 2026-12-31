/// Search page module (`/js/pages/search.js`): Soulseek, laid out as the
/// phone's Search (5.3): the box, Folders or Tracks, one Filters button and
/// one status button (`soulseek_session.dart`). The device that searched
/// ranks and filters the results; this page draws the rows it is given, in
/// that order, and keeps them when you go elsewhere and come back.
const uiPageSearchJs = r'''
import {app} from '/js/state.js';
import {$, get, secHead, el, icon, size, mmss, fill, btn, empty, notice, item, notify, go, phoneAway} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {
  SK, onSoulseek, slskVia, slskSt, slskCan, slskCall, takeState, unavailableHere, checkVpn, followPhone,
  goOnline, openSoulseek, drawStatusButton, drawDownloadsButtons, transferMessage, fileSpecs, soulseekDownloadFiles, saveToWishlist,
} from '/js/soulseek.js';
import {recentSearches, rememberSearch, completionFor, matchingRecent, ghostText, recentRow} from '/js/suggest.js';
import {confirmPrompt, openSheet} from '/js/components.js';
import {artistArt, coverArt, resultCover} from '/js/covers.js';
import {tile, releaseTiles} from '/js/pages/home.js';

const SR = {
  q: '',             // what is in the box
  asked: '',         // the words the results on the page answer
  searchId: null,    // the search running now
  searchUnsub: null,
  rowsFor: null,     // the search the rows belong to
  rows: null,        // its ranked rows (search.rows)
  rowsKey: '',
  stable: [],        // the rows on the page, in their current order
  better: 0,
  scrolled: false,
  stopped: false,
  error: null,       // why the search failed
  rowsError: null,   // why its rows could not be read
  showN: {},         // rows shown per list
  filtersOpen: false,
  filterText: '',
  expanded: new Set(),
  folders: new Map(), // whole folders read from people: 'user|folder' → {state, files, why}
  sourceChoices: new Map(),
  selecting: false,
  picked: new Map(),
  quality: 'cd',
  targets: null,
  targetsPending: null,
  selectedTarget: null,
  selectedTier: null,
  recovery: new Set(),
  lastLive: false,
  reading: '',       // folders being read for a download
  landing: null,
  landingAt: 0,
  landingLoading: false,
  scrollY: 0,
};

const onPage = () => document.body.dataset.page === 'search';
const draw = () => { if (app.S && onPage()) drawPage(); };

// The person's Soulseek colour, as the phone has it.
let paletteDevice = null, paletteAt = 0;
async function refreshPalette(s) {
  const device = rpcCan(s, 'search.palette') ? JSON.stringify([s.live.since, s.live.devices]) : null;
  const page = $('searchBox').closest('.page'), prop = '--search-soulseek-shared';
  if (device !== paletteDevice) { paletteDevice = device; paletteAt = 0; page.style.removeProperty(prop); }
  if (!device || Date.now() - paletteAt < 30000) return;
  paletteAt = Date.now();
  try {
    const palette = await rpcCall('search.palette', {}, {timeoutMs: 5000});
    const color = palette?.sources?.soulseek;
    if (paletteDevice === device && /^#[\da-f]{6}$/i.test(color)) page.style.setProperty(prop, color);
  } catch (_) {
    // The page's theme supplies the colour while the phone can't.
  }
}

// ── Filters (kept, like the phone's SearchRefine) ──

const RF_KEY = 'maian.searchRefine.v1';
const RF_DEFAULT = {sort: 'relevance', hideOwned: false, lossless: false, freeSlot: false, format: '', minBr: 0, view: 'files'};
const RF = (() => {
  let saved = {};
  try { saved = JSON.parse(localStorage.getItem(RF_KEY) || '{}') || {}; } catch (_) {}
  return {...RF_DEFAULT, ...(saved.soulseek || {})};
})();
function saveRf() { try { localStorage.setItem(RF_KEY, JSON.stringify({soulseek: RF})); } catch (_) {} }

const SORTS = [['relevance', 'Best match'], ['quality', 'Quality'], ['size', 'Largest'], ['speed', 'Fastest peer'], ['queue', 'Shortest queue'], ['title', 'Title A–Z'], ['peer', 'User A–Z']];

const refineWire = () => ({sort: RF.sort, text: SR.filterText.trim(), hide_owned: !!RF.hideOwned, lossless_only: !!RF.lossless,
  free_slot_only: !!RF.freeSlot, formats: RF.format ? [RF.format] : [], min_bitrate: RF.minBr || 0});
const wantedView = () => RF.view === 'folders' ? 'folders' : 'files';
const rowsKey = () => JSON.stringify([wantedView(), refineWire()]);
const filterCount = () => [RF.sort !== 'relevance', SR.filterText.trim(), RF.hideOwned, RF.lossless, RF.freeSlot, RF.format, RF.minBr].filter(Boolean).length;

// ── Rows ──

const rowKey = it => it.group_id || String(it.id ?? it.filename ?? it.folder);

// A folder comes with its songs in short (RankedSearches): what they share is
// the folder's, or the person's who has it.
function wholeRow(row) {
  if (!row.songs) return row;
  const files = from => (from.songs || []).map(({title, owned, ...f}) => {
    const cut = Math.max(f.filename.lastIndexOf('\\'), f.filename.lastIndexOf('/')), basename = f.filename.slice(cut + 1), dot = basename.lastIndexOf('.');
    const extension = dot < 0 ? '' : basename.slice(dot + 1).toLowerCase();
    return {media_type: 'track', id: from.username + '|' + f.filename, username: from.username, filename: f.filename, size: f.size,
      free_slot: from.free_slot, queue_length: from.queue_length, upload_speed: from.upload_speed, is_in_library: !!owned,
      about: {...row.about, title}, file: {isLossless: false, isVbr: false, ...f, basename, folder: f.filename.slice(0, Math.max(cut, 0)), extension}};
  });
  return {...row, files: files(row), sources: (row.sources || []).map(s => s.songs ? {...s, files: files(s)} : s)};
}

/// Takes [data] as the rows for the choices [key]. While answers still come
/// in, or once you have scrolled, the rows on the page keep their place and
/// better ones wait behind "N better matches" (the phone's StableOrder).
function acceptRows(data, key) {
  data.rows = (data.rows || []).map(wholeRow);
  const ids = data.rows.map(rowKey);
  const hold = key === SR.rowsKey && SR.stable.length && (SR.searchId || SR.scrolled);
  // Only the first rows were sent: one on the page that is not among them is
  // further down now, not gone.
  if (hold && data.shown > ids.length) {
    const sent = new Set(ids);
    for (const row of visibleRows()) if (!sent.has(rowKey(row))) { data.rows.push(row); ids.push(rowKey(row)); }
  }
  if (!hold) {
    SR.stable = ids;
    SR.better = 0;
  } else {
    const incoming = new Set(ids);
    const kept = SR.stable.filter(id => incoming.has(id));
    const known = new Set(kept);
    const last = ids.findLastIndex(id => known.has(id));
    SR.better = ids.slice(0, last + 1).filter(id => !known.has(id)).length;
    SR.stable = [...kept, ...ids.slice(last + 1)];
  }
  SR.rows = data;
  SR.rowsKey = key;
  SR.rowsError = null;
}

function visibleRows() {
  const byId = new Map((SR.rows?.rows || []).map(row => [rowKey(row), row]));
  return SR.stable.map(id => byId.get(id)).filter(Boolean);
}

function showBetter() {
  SR.stable = (SR.rows?.rows || []).map(rowKey);
  SR.better = 0;
  draw();
}

/// Reads the rows of the search on the page, for the view and filters picked
/// now. The rows on the page stay until these arrive.
let rowsAsked = 0, rowsTaken = 0;
async function loadRows() {
  const id = SR.rowsFor;
  if (!id || !slskCan('search.rows')) { draw(); return; }
  const seq = ++rowsAsked, key = rowsKey();
  const late = () => SR.rowsFor !== id || seq < rowsTaken || key !== rowsKey();
  try {
    const res = await rpcCall('search.rows', {searchId: id, source: 'soulseek', view: wantedView(), refine: refineWire(), most: mostRows()}, {timeoutMs: 15000});
    if (late()) return;
    rowsTaken = seq;
    acceptRows(res, key);
  } catch (e) {
    if (late()) return;
    // A search that failed before it began has no rows to say sorry for.
    if (!(e.code === 'not_found' && SR.error)) SR.rowsError = e.message || 'Could not load the results';
  }
  draw();
}

// ── Searching ──

function forgetSearch() {
  if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
  if (SR.searchId) rpcCancel(SR.searchId).catch(() => {});
  Object.assign(SR, {searchId: null, rowsFor: null, rows: null, rowsKey: '', stable: [], better: 0, scrolled: false, stopped: false,
    error: null, rowsError: null, asked: '', showN: {}, selecting: false, filterText: ''});
  $('searchFilter').value = '';
  SR.picked.clear();
  SR.expanded.clear();
  SR.folders.clear();
  SR.sourceChoices.clear();
  SK.ranOn = null;
}

function stopSearch() {
  if (!SR.searchId) return;
  rpcCancel(SR.searchId).catch(() => {});
  endSearch();
  SR.stopped = true;
  loadRows();
}

function endSearch() {
  SR.searchId = null;
  if (SR.searchUnsub) { SR.searchUnsub(); SR.searchUnsub = null; }
}

let runs = 0;
async function runSearch() {
  const q = SR.q.trim();
  if (!q) return;
  rememberSearch(q);
  const run = ++runs;
  if (!slskSt()?.connected) {
    // The results on the page stay until a new search really starts.
    SR.error = null;
    const ranOn = SK.ranOn;
    SK.ranOn = null;
    const r = await goOnline();
    if (run !== runs) return;
    if (!r.ok) {
      SK.ranOn = ranOn;
      SR.error = r.why || null; draw(); return; }
  }
  forgetSearch();
  SK.ranOn = slskVia();
  const id = 'slsk_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 7);
  SR.asked = q;
  SR.searchId = SR.rowsFor = id;
  loadTargets();
  const key = SR.rowsKey = rowsKey();
  SR.searchUnsub = app.events.onRpcEvent(id, ev => {
    if (SR.searchId !== id || !ev) return;
    if (ev.kind === 'error') { SR.error = ev.message || 'Soulseek search error'; draw(); }
    if (ev.kind !== 'rows') return;
    // Ranked with the choices the search started with; after a change, ask
    // for them with the new ones.
    if (rowsKey() === key) { acceptRows(ev, key); draw(); } else loadRows();
  });
  window.scrollTo(0, 0);
  draw();
  try {
    const res = await slskCall('soulseek.search', {query: q, rows: true, view: wantedView(), refine: refineWire(), most: mostRows()}, {timeoutMs: 55000, id});
    takeState(res?.soulseek);
  } catch (e) {
    if (SR.searchId === id && e.code !== 'cancelled') SR.error = e.message || 'The Soulseek search failed';
  }
  if (SR.searchId !== id) return;
  endSearch();
  // The answer and the last rows travel separately and the answer often wins:
  // read the whole list before saying what was found.
  await loadRows();
}

// ── Recent searches, before a search ──

/// The phone's new releases, and what was played most here in the last month.
async function loadLanding() {
  if (SR.landingLoading) return;
  SR.landingLoading = true;
  SR.landingAt = Date.now();
  const phone = rpcCan(app.S, 'search.landing')
    ? rpcCall('search.landing', {refresh: false}, {timeoutMs: 25000}).then(l => { SR.landing = l; draw(); }).catch(() => {}) : null;
  const top = get('/api/library/stats?days=30').then(t => { SR.top = t; draw(); }).catch(() => {});
  await Promise.all([phone, top]);
  SR.landingLoading = false;
}

function runQuery(q) {
  SR.q = q;
  $('searchQ').value = q;
  runSearch();
}

const recents = () => recentSearches((SR.landing && SR.landing.recent) || []);

/// The page before a search, as the phone's: what you searched last, what is
/// new, and what you play most. Built once for what it shows.
let landingSig = '', landingBox = null;
function landing() {
  const list = recents().slice(0, 10), L = SR.landing || {}, secs = L.sections || {}, top = SR.top || {};
  const news = secs.newReleases === false ? [] : L.newReleases || [];
  const artists = secs.topArtists === false ? [] : (top.topArtists || []).slice(0, 12);
  const songs = secs.mostListened === false ? [] : (top.topTracks || []).filter(t => t.p).slice(0, 12);
  const canImg = rpcCan(app.S, 'search.image') || !!(app.S.online_here && app.S.online_here.available), play = app.canDo('play_paths');
  const sig = JSON.stringify([list, news.map(r => [r.artist, r.title, r.cover]), artists.map(a => a.name), songs.map(t => t.p), canImg, play, !!app.S.artist_art]);
  if (landingBox && sig === landingSig) return landingBox;
  landingSig = sig;
  const shelf = (title, desc, tiles) => tiles.length ? el('section', {class: 'sec'}, secHead(title, desc), el('div', {class: 'shelf'}, tiles)) : null;
  const plays = n => n + (n === 1 ? ' play' : ' plays');
  landingBox = el('div', {class: 'search-landing'},
    list.length ? el('div', {class: 'recent-chips'}, list.map(q => el('button', {class: 'chip', type: 'button', onclick: () => runQuery(q)}, icon('clock'), q)))
      : !news.length && !artists.length && !songs.length ? el('div', {class: 'card'}, empty('search', 'Search the Soulseek network', 'Type an artist, album or track and press Enter.')) : null,
    shelf('New from your artists', 'Click one to find it.', releaseTiles(news, canImg)),
    shelf('Your top artists', 'The last 30 days. Click one to find more of them.', artists.map(a => tile(artistArt(a.name), a.name, plays(a.n), {key: 'a:' + a.name, open: () => runQuery(a.name), hint: 'Search for ' + a.name}))),
    shelf('Your top songs', 'The last 30 days.', songs.map((t, i) => tile(coverArt(t.p, {seed: t.t}), t.t, (t.by || [t.a]).join(', '),
      {key: 't:' + t.p, note: plays(t.n), open: play ? () => app.playPaths(songs.map(x => x.p), i, 'Your top songs') : null, play: play ? () => app.playPaths(songs.map(x => x.p), i, 'Your top songs') : null}))));
  return landingBox;
}

// ── A result ──

const resultKind = it => it.media_type || (it.files ? 'album' : 'track');
const folderName = f => String(f || '').split(/[\\/]/).filter(Boolean).pop() || f || 'Folder';
// The names read out of the folder it is shared in (shared_name.dart); a phone
// before 5.3's last builds sends none, and the row shows what it did.
const resultAlbum = it => it.about?.album ? it.about.album + (it.about.disc ? ' · CD ' + it.about.disc : '') : '';
const resultTitle = it => (resultKind(it) === 'track' ? it.about?.title : resultAlbum(it))
  || it.ui_title || it.title || it.name || it.file?.basename || folderName(it.folder);
const resultBy = it => it.about ? it.about.artist : it.ui_subtitle || it.artist;
const resultArt = it => resultCover(it.about?.artist || it.artist || '', it.about?.album || it.album || (resultKind(it) === 'track' ? '' : it.name) || '',
  it.about?.album || resultTitle(it));
// The name it is really shared under.
const sharedAs = it => it.file?.filename || it.filename || it.folder || resultTitle(it);
const resultKey = it => `${resultKind(it)}:${rowKey(it)}`;
const sourceEntries = it => it.sources?.length ? it.sources : [it];
const sourceChoice = it => sourceEntries(it).find(peer => peer.username === SR.sourceChoices.get(resultKey(it)))
  || sourceEntries(it)[it.best_source ?? 0] || it;
const songs = n => n.toLocaleString() + (n === 1 ? ' song' : ' songs');

// The files of a folder that matched the words, from [peer].
function matchedRows(it, peer) {
  // The filters are applied already. The top list is the default person's.
  return (peer.username === it.username ? it.files : peer.files) || [];
}

const folderPath = (it, peer) => matchedRows(it, peer)[0]?.file?.folder || peer.folder || it.folder || '';
const wholeFolder = (it, peer = sourceChoice(it)) => SR.folders.get(peer.username + '|' + folderPath(it, peer));

/// Reads every song of the folder [it] from the person chosen: a search only
/// finds the songs whose names match its words.
function loadFolder(it) {
  const peer = sourceChoice(it), folder = folderPath(it, peer), key = peer.username + '|' + folder;
  const had = SR.folders.get(key);
  if (had && had.state !== 'failed') return had.done;
  if (!folder || !slskCan('soulseek.folder')) return Promise.resolve();
  const F = {state: 'loading', files: null, why: ''};
  SR.folders.set(key, F);
  F.done = slskCall('soulseek.folder', {username: peer.username, folder}, {timeoutMs: 30000}).then(res => {
    if (!res?.files?.length) throw new Error(peer.username + ' sent an empty folder.');
    // An empty file can't be downloaded, and would stop the others.
    F.files = res.files.filter(f => f.file?.size > 0).map(f => ({...f, free_slot: peer.free_slot, queue_length: peer.queue_length, upload_speed: peer.upload_speed}));
    F.state = 'ready';
  }).catch(e => { F.state = 'failed'; F.why = e.message || 'The folder could not be read.'; }).then(draw);
  draw();
  return F.done;
}

const childRows = it => wholeFolder(it)?.files || matchedRows(it, sourceChoice(it));

function filesFor(it, peer = sourceChoice(it)) {
  if (resultKind(it) === 'track') return peer.file ? [peer.file] : [];
  return (wholeFolder(it, peer)?.files || matchedRows(it, peer)).map(row => row.file).filter(Boolean);
}

function toggleBranch(it) {
  const key = resultKey(it);
  if (!SR.expanded.delete(key)) { SR.expanded.add(key); loadFolder(it); }
  draw();
}

function transferFor(it, parent) {
  const group = parent?.group_id || it.group_id;
  const peers = sourceEntries(it);
  const transfers = slskSt()?.transfers || [];
  const matches = transfers.filter(transfer => !SK.dismissals.has(transfer.id) &&
    peers.some(peer => peer.username === transfer.username && filesFor(it, peer).some(file => file.filename === transfer.filename)));
  const related = matches.filter(transfer => transfer.groupId === group && transfer.searchId === SR.rowsFor);
  const candidates = related.length ? related : matches;
  return candidates.findLast(transfer => transferMessage(transfer).tone === 'working' || transferMessage(transfer).tone === 'waiting') || candidates.at(-1);
}

async function tryElse(transfer) {
  if (SR.recovery.has(transfer.id)) return;
  SR.recovery.add(transfer.id);
  try {
    const message = transferMessage(transfer);
    const confirmed = await confirmPrompt({title: message.actionLabel || 'Try someone else',
      message: `${message.line} Ask another source for ${transfer.basename || 'this file'}?`, confirm: 'Get from another source'});
    if (!confirmed) return;
    const res = await slskCall('soulseek.try_else', {transferId: transfer.id}, {timeoutMs: 25000});
    takeState(res?.soulseek);
    notify('Queued from ' + res.from);
    draw();
  } catch (e) {
    notify(e.message || 'Could not find another source', {kind: 'problem'});
  } finally {
    SR.recovery.delete(transfer.id);
  }
}

function recoveryButton(transfer) {
  const message = transferMessage(transfer);
  return transfer && message.actionLabel && slskCan('soulseek.try_else') &&
    message.action === 'trySomeoneElse'
    ? btn(message.actionLabel, () => tryElse(transfer), 'ghost small', 'refresh') : null;
}

// ── Get ──

const fallbackTiers = [
  {key: 'mp3', label: 'High', subtitle: 'MP3 / AAC 320 kbps'},
  {key: 'cd', label: 'CD Quality', subtitle: '16-bit FLAC'},
  {key: 'hires', label: 'Hi-Res', subtitle: 'Best copy available'},
];
const phoneTarget = {uid: '', name: 'This phone', kind: 'phone'};

function loadTargets(force = false) {
  if (!rpcCan(app.S, 'downloads.targets')) {
    SR.targets = null;
    return Promise.resolve(null);
  }
  if (SR.targetsPending) return SR.targetsPending;
  if (!force && SR.targets) return Promise.resolve(SR.targets);
  SR.targetsPending = rpcCall('downloads.targets', {}, {timeoutMs: 8000})
    .then(data => {
      SR.targets = data;
      draw();
      return data;
    })
    .catch(() => null)
    .finally(() => { SR.targetsPending = null; });
  return SR.targetsPending;
}

// Soulseek files found on this computer download on it: the rows and the
// peers live here, so the label names it and offers nothing else (5.2 F3).
const thisMac = () => ({uid: 'this', name: app.S?.name || 'this computer', kind: 'mac'});

function downloadOptions() {
  const targets = (SR.targets?.targets || []).filter(device => device.can?.includes('soulseek') && device.reachable);
  const devices = slskVia() === 'mac' ? [thisMac()]
    : SR.targets ? targets : [phoneTarget];
  const tiers = SR.targets?.tiers?.length ? SR.targets.tiers : fallbackTiers;
  const device = devices.find(it => it.uid === (SR.selectedTarget ?? SR.targets?.defaults?.soulseek)) || devices[0];
  const tier = tiers.find(it => it.key === (SR.selectedTier || app.S?.shared?.default_quality || SR.targets?.defaultTier || SK.downloads?.defaultQuality || SR.quality)) || tiers[0];
  return {devices, tiers, device, tier};
}

// Every device by its name, never "Server" or "this phone" (5.2 F3): the
// phone's own entry is the linked phone.
const deviceName = it => it.kind === 'phone' && !it.uid ? (app.S?.live?.devices?.[0] || 'your phone') : it.name;
const getLabel = (tier, device, what = 'Get') => device ? `${what} · ${tier.label} · on ${deviceName(device)}` : what;

async function openGet(rows, onQueued = () => {}) {
  const searchId = SR.rowsFor;
  const canLoadTargets = rpcCan(app.S, 'downloads.targets');
  if (!await loadTargets(true) && canLoadTargets) {
    notify('Could not check which devices can download. Try Get again.', {kind: 'problem'});
    return;
  }
  // A few people at a time, however many folders are picked.
  const folders = rows.filter(it => resultKind(it) !== 'track' && !wholeFolder(it)?.files);
  if (folders.length && slskCan('soulseek.folder')) {
    SR.reading = folders.length === 1 ? 'Reading the whole folder…' : 'Reading ' + folders.length + ' folders…';
    draw();
  }
  const next = async () => { while (folders.length) await loadFolder(folders.shift()); };
  await Promise.all([next(), next(), next(), next()]);
  SR.reading = '';
  draw();
  const part = rows.map(it => wholeFolder(it)).find(F => F?.state === 'failed');
  const count = rows.reduce((n, it) => n + filesFor(it).length, 0);
  const options = downloadOptions();
  let {device, tier} = options;
  const title = rows.length === 1 ? resultTitle(rows[0]) : rows.length + ' selected';
  if (!device) {
    openSheet({title: 'Get music', subtitle: title, body: empty('down', 'No download device is reachable',
      'Connect a device that can download from Soulseek and try again.')});
    return;
  }
  let busy = false;
  async function send() {
    if (busy) return;
    busy = true;
    submit.disabled = true;
    const params = {...(device.uid ? {on: device.uid} : {}), qualityTier: tier.key};
    const queued = [];
    let retryHere = false;
    try {
      const submitted = new Map();
      for (const row of rows) {
        const peer = sourceChoice(row);
        const files = filesFor(row, peer);
        if (!peer.username || !files.length) continue;
        const known = submitted.get(peer.username) || new Set();
        const newFiles = files.filter(file => !known.has(file.filename));
        if (newFiles.length) await soulseekDownloadFiles(peer.username, newFiles, {...params, searchId, groupId: row.group_id});
        for (const file of newFiles) known.add(file.filename);
        submitted.set(peer.username, known);
        queued.push(row);
      }
      if (!queued.length) throw new Error('There are no files to download.');
      SR.selectedTarget = device.uid;
      SR.selectedTier = tier.key;
      notify('Queued ' + title + ' on ' + deviceName(device));
    } catch (e) {
      notify(e.message || 'Could not queue download', {kind: 'problem'});
      const phone = options.devices.find(target => !target.uid);
      if (phone && device.uid && !queued.length && e.details?.action === 'downloadOnThisPhone') {
        retryHere = await confirmPrompt({title: 'Could not queue download', message: e.message,
          confirm: 'Download on ' + deviceName(phone) + ' instead'});
        if (retryHere) {
          device = phone;
          busy = false;
          return send();
        }
      }
    } finally {
      if (!retryHere) {
        onQueued(queued);
        sheet.close();
        draw();
      }
    }
  }
  const submit = btn(getLabel(tier, device), send, 'primary');
  const conversion = el('p', {class: 'small mute'});
  function update() {
    submit.textContent = getLabel(tier, device);
    conversion.textContent = tier.key === 'mp3' && rows.every(it => it.lossless ?? it.file?.isLossless)
      ? 'These lossless files will be converted to AAC 320.' : '';
  }
  function choices(label, name, list, selected, pick, text) {
    return el('fieldset', {}, el('legend', {}, label), ...list.map(value => el('label', {},
      el('input', {type: 'radio', name, checked: value === selected, onchange: () => { pick(value); update(); }}), text(value))));
  }
  const sheet = openSheet({title: 'Get music', subtitle: title,
    body: el('div', {class: 'search-get-options'},
      el('p', {class: 'small mute'}, songs(count) + (rows.length === 1 ? ' from ' + sourceChoice(rows[0]).username : '')),
      part ? notice('warn', 'alert', part.why + ' Only the songs that matched your search can be downloaded.') : null,
      choices('Quality', 'search-tier', options.tiers, tier, value => { tier = value; },
        value => el('span', {}, el('b', {}, value.label), ' · ' + (value.key === 'mp3' ? 'MP3 / AAC 320 kbps (converted if needed)' : value.subtitle || ''))),
      choices('On', 'search-device', options.devices, device, value => { device = value; },
        value => deviceName(value)), conversion), actions: [submit]});
  update();
}

// ── Selecting ──

function selectionToggle(it, checked) {
  SR.selecting = true;
  if (checked) SR.picked.set(resultKey(it), it);
  else SR.picked.delete(resultKey(it));
  draw();
}

function endSelection() {
  SR.selecting = false;
  SR.picked.clear();
  draw();
}

function drawSelection(rows) {
  const bar = $('searchSelection');
  bar.hidden = !SR.selecting;
  bar.classList.toggle('show', SR.selecting);
  if (!SR.selecting) return;
  const get = btn('Get selected', () => openGet([...SR.picked.values()], queued => {
    for (const it of queued) SR.picked.delete(resultKey(it));
    if (!SR.picked.size) endSelection();
  }), 'primary small', 'down');
  get.disabled = !SR.picked.size;
  fill(bar, el('button', {class: 'ghost icon', title: 'Cancel selection', 'aria-label': 'Cancel selection', onclick: endSelection}, icon('x')),
    el('b', {role: 'status'}, SR.picked.size + ' selected'),
    btn('Select all', () => { for (const it of rows) SR.picked.set(resultKey(it), it); draw(); }, 'ghost small'), get);
}

// ── Drawing a result ──

function availability(peer) {
  if (peer.offline || peer.online === false) return ['offline', 'Offline'];
  if (peer.free_slot) return ['free', 'Free upload slot'];
  return ['queued', 'In queue' + (peer.queue_length ? ' · ' + peer.queue_length : '')];
}

function formatBadge(it) {
  const q = it.quality || it.best_quality || it.best?.quality;
  const f = it.file || it.best?.file;
  const depth = q?.bit_depth || f?.bitDepth || it.bit_depth;
  const ext = q?.ext || f?.extension || it.extension || (it.quality_badge?.match(/FLAC|MP3|AAC|ALAC/i) || [])[0] || '';
  const lossless = q?.lossless ?? f?.isLossless ?? it.lossless ?? /^(flac|alac|wav)$/i.test(ext);
  const label = depth > 16 ? depth + '-bit' : ext.toUpperCase() || it.quality_badge;
  return label ? el('span', {class: 'search-format ' + (depth > 16 ? 'hi' : lossless ? 'lossless' : 'lossy')}, label) : null;
}

function choosePeer(it, reopen) {
  const peers = sourceEntries(it);
  const sheet = openSheet({title: 'Choose source', subtitle: resultTitle(it),
    body: el('div', {class: 'list'}, peers.map(peer => {
      const [, status] = availability(peer);
      return item('', 'user', peer.username, [status, size(peer.size || peer.file?.size)].join(' · '),
        btn(peer === sourceChoice(it) ? 'Selected' : 'Use this source', () => {
          SR.sourceChoices.set(resultKey(it), peer.username);
          sheet.close();
          if (SR.expanded.has(resultKey(it))) loadFolder(it);
          draw();
          reopen();
        }, 'ghost'));
    }))});
}

function resultDetails(it, parent) {
  const peer = sourceChoice(it);
  const files = filesFor(it, peer);
  const duration = files.reduce((total, file) => total + (file.lengthSeconds || 0), 0) || it.duration;
  const transfer = transferFor(it, parent);
  const {tier, device} = downloadOptions();
  const branch = resultKind(it) !== 'track';
  const action = (label, symbol, run) => btn(label, run, 'ghost search-menu-row', symbol);
  const sheet = openSheet({title: branch ? 'Folder details' : 'Track details', subtitle: resultTitle(it),
    body: el('div', {class: 'stack'},
      el('div', {class: 'card'}, el('b', {}, resultTitle(it)),
        el('p', {class: 'small mute'}, [resultBy(it), it.about?.year, it.size ? size(it.size) : null, duration ? mmss(duration) : null].filter(Boolean).join(' · ')),
        el('div', {class: 'row'}, formatBadge(it), el('span', {class: 'small mute'}, `${sourceEntries(it).length} source${sourceEntries(it).length === 1 ? '' : 's'} · ${peer.username}`))),
      el('div', {class: 'stack search-menu'},
        action(getLabel(tier, device, branch ? 'Get album' : 'Get'), 'down', () => { sheet.close(); openGet([it]); }),
        sourceEntries(it).length > 1 ? action('Choose source…', 'user', () => { sheet.close(); choosePeer(it, () => resultDetails(it, parent)); }) : null,
        recoveryButton(transfer),
        slskCan('soulseek.wishlist_add') ? action('Save to wishlist', 'list', () => saveToWishlist(resultTitle(it))) : null,
        action('Select', 'check', () => { sheet.close(); selectionToggle(it, true); })))});
}

function facts(it, parent) {
  const branch = resultKind(it) !== 'track';
  const sources = it.source_count || sourceEntries(it).length;
  const from = parent ? null : sources + (sources === 1 ? ' source' : ' sources');
  if (!branch) return [...(parent ? [] : it.about ? [it.about.artist, it.about.album] : [resultBy(it)]), ...(it.file ? fileSpecs(it.file).slice(1) : []), from];
  const F = wholeFolder(it), n = matchedRows(it, sourceChoice(it)).length;
  return [resultBy(it), it.about?.year, F?.files ? songs(F.files.length) : songs(n).replace(' ', ' matching '), from,
    // With one or two matches the numbers missing say nothing about the album.
    !F?.files && it.incomplete && n > 2 ? 'Incomplete' : null];
}

// A song's place in its album, as its file says.
const songNo = it => (/^\s*[A-Da-d]?(\d{1,3})(?!\d)/.exec(it.file?.basename || '') || / - (\d{1,3}) - /.exec(it.file?.basename || '') || [])[1]?.replace(/^0+(?=\d)/, '') || '';
const formatOf = it => formatBadge(it)?.textContent || '';

function renderResult(it, parent = null) {
  const key = resultKey(it), title = resultTitle(it);
  const branch = resultKind(it) !== 'track';
  const open = branch && SR.expanded.has(key);
  const selected = SR.selecting && SR.picked.has(key);
  const transfer = transferFor(it, parent);
  const message = transferMessage(transfer);
  const problem = message.tone === 'problem';
  const progress = transfer?.state === 'transferring' ? Math.max(0, Math.min(100, Math.round(100 * (transfer.bytes || 0) / (transfer.size || 1)))) : null;
  const [presence, presenceLabel] = availability(sourceChoice(it));
  const label = el('span', {class: 'grow', style: 'min-width:0'}, el('b', {class: 'search-line search-title ell', title: sharedAs(it)}, title),
    el('span', {class: 'search-line search-sub ell ' + (problem ? 'problem' : 'mute')}, message.line || facts(it, parent).filter(Boolean).join(' · ')));
  const details = () => resultDetails(it, parent);
  const owned = it.is_in_library || it.owned_badge ? el('span', {class: 'search-owned', title: it.owned_badge || 'In your library', role: 'img', 'aria-label': it.owned_badge || 'In your library'}, icon('check')) : null;
  // In an open album a song has its number, and its format only where it differs.
  const lead = parent ? el('span', {class: 'search-no num', 'aria-hidden': 'true'}, songNo(it) || icon('note'))
    : el('span', {class: 'search-art'}, resultArt(it), owned);
  const badge = parent && formatOf(it) === formatOf(parent) ? null : formatBadge(it);
  const dot = parent ? null : el('span', {class: 'dot ' + presence, title: presenceLabel, role: 'img', 'aria-label': presenceLabel});
  const row = el('div', {class: ['search-result', open && 'open', selected && 'selected', problem && 'problem'].filter(Boolean).join(' '),
    'data-result': key, oncontextmenu: e => { e.preventDefault(); details(); }},
    SR.selecting ? el('input', {type: 'checkbox', checked: selected, 'aria-label': 'Select ' + title, onchange: e => selectionToggle(it, e.target.checked)}) : null,
    branch ? el('button', {class: 'ghost search-toggle', 'aria-expanded': String(open), onclick: () => toggleBranch(it)}, lead, label, badge, dot, el('span', {class: 'chevron'}, icon('chev')))
      : [lead, label],
    !SR.selecting ? el('div', {class: 'row search-end'},
      ...(branch ? [] : [parent ? owned : null, badge, dot]),
      recoveryButton(transfer),
      !branch && progress !== null ? el('button', {class: 'search-progress-ring', style: '--progress:' + progress + '%',
        'aria-label': `Download progress, ${progress}%`, title: progress + '%', onclick: () => go('downloads')}, icon('down')) : null,
      !branch && progress === null && !problem ? el('button', {class: 'ghost icon', title: 'Get ' + title, 'aria-label': 'Get ' + title, onclick: () => openGet([it])}, icon('down')) : null,
      el('button', {class: 'ghost icon', title: 'More for ' + title, 'aria-label': 'More for ' + title, onclick: details}, icon('more'))) : null);
  if (parent) row.classList.add('song');
  if (!branch) return row;
  const F = wholeFolder(it);
  const {tier, device} = downloadOptions();
  return el('div', {class: 'search-branch' + (open ? ' open' : ''), 'data-branch': key}, row,
    el('div', {class: 'search-children-wrap'},
      el('div', {class: 'search-children'}, open ? [
        F?.state === 'loading' ? el('div', {class: 'search-folder-note small mute', role: 'status'}, 'Reading the whole folder from ' + sourceChoice(it).username + '…') : null,
        F?.state === 'failed' ? el('div', {class: 'search-folder-note small mute'}, F.why + ' These are the songs that matched. ', btn('Try again', () => loadFolder(it), 'ghost small')) : null,
        ...childRows(it).map(child => renderResult(child, it)),
        !SR.selecting ? el('div', {class: 'search-get'}, btn(getLabel(tier, device, 'Get album'), () => openGet([it]), 'primary small', 'down')) : null,
      ] : null)));
}

// Rows that look the same keep their place in the page, so hover, focus and
// scrolling never jump. Everything renderResult shows is in here.
function resultSignature(it, parent = null) {
  const key = resultKey(it), open = SR.expanded.has(key);
  const transfer = transferFor(it, parent), message = transferMessage(transfer), F = resultKind(it) !== 'track' ? wholeFolder(it) : null;
  const {tier, device} = downloadOptions();
  return JSON.stringify([key, resultTitle(it), facts(it, parent), formatBadge(it)?.textContent, it.is_in_library, it.owned_badge,
    SR.selecting ? (SR.picked.has(key) ? 2 : 1) : 0, sourceChoice(it).username, availability(sourceChoice(it)), it.source_count,
    transfer && [transfer.id, transfer.state, transfer.bytes, message.line, message.actionLabel],
    open && [F?.state, tier.key, device && deviceName(device), childRows(it).map(child => resultSignature(child, it))]]);
}

function syncChildren(parent, kids) {
  const flat = kids.flat().filter(Boolean);
  const keep = new Set(flat);
  for (const old of [...parent.children]) {
    if (!keep.has(old)) old.remove();
  }
  for (let i = 0; i < flat.length; i++) {
    const want = flat[i];
    if (parent.children[i] !== want) parent.insertBefore(want, parent.children[i] || null);
  }
}

const calm = matchMedia('(prefers-reduced-motion:reduce)');

// Rows that change places slide to the new one; only what is on screen.
function slideRows(card, change) {
  const was = new Map();
  if (!calm.matches) for (const row of card.children) {
    const y = row.getBoundingClientRect().top;
    if (y > innerHeight) break;
    if (row._rk) was.set(row, y);
  }
  const order = [...was.keys()];
  change();
  const now = order.filter(row => row.isConnected);
  // Nothing passed anything else: the rows are where they were.
  const kids = [...card.children];
  if (!now.some((row, i) => kids[i] !== row)) return;
  for (const row of now) {
    const by = was.get(row) - row.getBoundingClientRect().top;
    if (Math.abs(by) > 1) row.animate([{transform: `translateY(${by}px)`}, {transform: 'none'}], {duration: 320, easing: 'cubic-bezier(.2,.8,.2,1)'});
  }
}

/// While nobody has answered yet: the rows to come, as on the phone.
function waitingRows() {
  return el('div', {class: 'card search-list search-waiting', 'aria-hidden': 'true'}, Array.from({length: 7}, (_, i) =>
    el('div', {class: 'search-result', style: `--i:${i}`}, el('span', {class: 'search-art'}), el('span', {class: 'grow'},
      el('i', {style: `width:${[34, 26, 41, 22, 37, 29, 24][i]}%`}), el('i', {style: `width:${[20, 24, 17, 22, 15, 21, 18][i]}%`})))));
}

function reconcileResultCard(existingCard, list, capKey) {
  const card = existingCard || el('div', {class: 'card search-list', 'data-keyed-list': capKey});
  const n = SR.showN[capKey] || SHOW_STEP;
  const shown = list.slice(0, n);
  const byKey = new Map();
  for (const node of [...card.children]) {
    if (node._rk) byKey.set(node._rk, node);
  }
  const nextNodes = [];
  let came = 0;
  for (const it of shown) {
    const k = resultKey(it);
    const sig = resultSignature(it);
    let node = byKey.get(k);
    if (!node || node._sig !== sig) {
      const fresh = renderResult(it);
      // The same picture stays, so it never blinks.
      const art = node?.querySelector('.search-art>.cover'), next = fresh.querySelector('.search-art>.cover');
      if (art && next && art.dataset.pic === next.dataset.pic) next.replaceWith(art);
      if (!node) {
        fresh.classList.add('came');
        fresh.style.setProperty('--i', Math.min(came++, 10));
        fresh.addEventListener('animationend', e => { if (e.target === fresh) fresh.classList.remove('came'); });
      }
      if (node && node.classList.contains('search-branch') && fresh.classList.contains('search-branch')) {
        // Keep the branch & grid wrapper in place so grid-template-rows animates (F9).
        node.firstElementChild.replaceWith(fresh.firstElementChild);
        const wrap = node.querySelector(':scope > .search-children-wrap');
        const freshChildren = fresh.querySelector(':scope > .search-children-wrap > .search-children');
        if (wrap && freshChildren) wrap.firstElementChild.replaceWith(freshChildren);
        node.classList.toggle('open', fresh.classList.contains('open'));
        node._sig = sig;
      } else {
        node = fresh;
        node._rk = k;
        node._sig = sig;
      }
    }
    nextNodes.push(node);
  }
  if (list.length > n || SR.rows.shown > list.length) {
    let sentinel = card.querySelector('.search-sentinel');
    if (!sentinel || sentinel.dataset.revealKey !== capKey) {
      sentinel = el('div', {class: 'search-sentinel', 'data-reveal-key': capKey, 'aria-hidden': 'true'});
      if (revealObserver) revealObserver.observe(sentinel);
    }
    nextNodes.push(sentinel);
  }
  slideRows(card, () => syncChildren(card, nextNodes));
  return card;
}

// Reveal-on-scroll (F10): no "Show more" button and no remaining count.
const SHOW_STEP = 100;
// A step more than the page shows, so scrolling on rarely waits.
const mostRows = () => (SR.showN[wantedView()] || SHOW_STEP) + SHOW_STEP;
const revealObserver = typeof IntersectionObserver !== 'undefined'
  ? new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        const key = entry.target.dataset.revealKey;
        if (!key) continue;
        revealObserver.unobserve(entry.target);
        SR.showN[key] = (SR.showN[key] || SHOW_STEP) + SHOW_STEP;
        draw();
        if (SR.rows?.shown > SR.rows?.rows.length) loadRows();
      }
    }, {rootMargin: '240px'})
  : null;

// ── Drawing the page ──

// The controls stay in the page, so typing in a filter never loses focus.
function syncControls() {
  const show = !!SR.rowsFor;
  $('searchViewBar').hidden = !show;
  $('searchRefine').hidden = !show || !SR.filtersOpen;
  if (!show) return;
  $('searchSort').value = RF.sort;
  $('searchHideOwned').checked = !!RF.hideOwned;
  for (const control of $('slskView').children) {
    const active = control.dataset.v === wantedView();
    control.classList.toggle('on', active);
    control.setAttribute('aria-pressed', String(active));
  }
  $('slskFormat').value = RF.format || '';
  $('slskMinBr').value = String(RF.minBr || 0);
  $('slskLossless').checked = !!RF.lossless;
  $('slskFree').checked = !!RF.freeSlot;
  $('searchSelect').hidden = !SR.rows?.shown;
  $('searchSelect').textContent = SR.selecting ? 'Done selecting' : 'Select';
  $('searchFilters').setAttribute('aria-expanded', String(SR.filtersOpen));
  $('searchFilterCount').textContent = filterCount() || '';
  $('searchRefineClear').hidden = !filterCount();
}

function clearRefine() {
  SR.filterText = '';
  $('searchFilter').value = '';
  Object.assign(RF, {...RF_DEFAULT, view: RF.view});
  saveRf();
  draw();
  loadRows();
}

function drawProgress() {
  const box = $('searchProgress');
  const n = SR.rows?.responses || 0, files = SR.rows?.files || 0;
  const people = n.toLocaleString() + (n === 1 ? ' person' : ' people'), found = files.toLocaleString() + (files === 1 ? ' file' : ' files');
  const text = SK.stage || SR.reading || (SR.searchId ? (n ? `Asking Soulseek… ${people}, ${found}` : 'Asking Soulseek…')
    : SR.rows ? `${SR.stopped ? 'Stopped' : 'Done'} — ${people} answered` : '');
  const busy = !!(SK.stage || SR.reading || SR.searchId);
  box.hidden = !text;
  fill(box, text ? el('div', {class: 'search-banner' + (busy ? ' busy' : '')},
    busy ? el('div', {class: 'bar indet', 'aria-hidden': 'true'}, el('i', {})) : null,
    el('div', {class: 'row between'}, el('span', {class: 'small mute', role: 'status'}, text),
      SR.searchId ? btn('Stop', stopSearch, 'ghost small') : null)) : null);
}

function resultEmpty(symbol, title, text, action) {
  return el('div', {class: 'card search-empty'}, empty(symbol, title, text),
    action ? el('div', {class: 'row', style: 'justify-content:center'}, action) : null);
}

function drawPage() {
  drawStatusButton($('slskStatusBtn'));
  drawDownloadsButtons(app.S);
  syncControls();
  drawProgress();
  const rows = visibleRows();
  const hidden = SR.rows && rows.length ? Math.max(0, (SR.rows.total || 0) - (SR.rows.shown ?? rows.length)) : 0;
  $('searchHidden').hidden = !hidden;
  if (hidden) fill('searchHidden',
    el('button', {class: 'ghost small', type: 'button', onclick: () => { SR.filtersOpen = true; draw(); }}, 'Filters hide ' + hidden.toLocaleString()),
    el('span', {class: 'mute'}, '·'),
    el('button', {class: 'ghost small', type: 'button', onclick: clearRefine}, 'Clear'));
  drawSelection(rows);
  syncChildren($('searchBody'), bodyParts(rows));
}

function bodyParts(rows) {
  const kids = [];
  if (SR.error) kids.push(notice('bad', 'alert', SR.error));
  if (SR.rowsError) kids.push(notice('bad', 'alert', SR.rowsError, btn('Try again', loadRows, 'ghost small')));
  if (!SR.rowsFor) {
    if (!slskCan('soulseek.state')) {
      const why = unavailableHere();
      return [el('div', {class: 'card'}, phoneAway(app.S, 'Soulseek can’t run here now', (why ? why + ' ' : '') + 'Connect the phone to search through it.', 'search'))];
    }
    return [...kids, landing()];
  }
  if (!slskCan('search.rows')) return [...kids, notice('warn', 'alert', 'Update Mai-An on the phone to see its results here.')];
  if (SR.better) kids.push(el('div', {class: 'card row between search-better'}, el('strong', {class: 'row'}, icon('spark'),
    `${SR.better} better ${SR.better === 1 ? 'match' : 'matches'}`), btn('Show', showBetter, 'ghost small')));
  if (rows.length) {
    const view = SR.rows.view;
    kids.push(reconcileResultCard($('searchBody').querySelector(`[data-keyed-list="${view}"]`), rows, view));
  } else if (SR.rows?.total) {
    kids.push(resultEmpty('sliders', 'No results match these filters.', '', btn('Clear filters', clearRefine, 'primary small')));
  } else if (SR.rows && !SR.searchId && !SR.error) {
    // Only the whole list, read after the search ended, can say this.
    kids.push(resultEmpty('search', SR.stopped ? 'Nothing found before you stopped.' : `Nobody shared anything matching “${SR.asked}”.`,
      'Try fewer words, or leave out the year or format.',
      slskCan('soulseek.wishlist_add') ? btn('Save to wishlist', () => saveToWishlist(SR.asked), 'primary small', 'list') : null));
  } else if (SR.searchId) {
    kids.push($('searchBody').querySelector('.search-waiting') || waitingRows());
  }
  return kids;
}

// ── The page's life ──

let shown = false;
export function renderSearch(s) {
  refreshPalette(s);
  const live = rpcCan(s, 'search.rows');
  if (live && !SR.lastLive) { SK.phone = null; SR.targets = null; }
  SR.lastLive = live;
  checkVpn(false);
  loadTargets();
  if (!SR.rowsFor && Date.now() - SR.landingAt > 60000) loadLanding();
  drawPage();
  if (shown) return;
  shown = true;
  // Back where you were.
  const y = SR.scrollY;
  if (y) requestAnimationFrame(() => window.scrollTo(0, y));
  else if (!SR.q) $('searchQ').focus();
}

/// The page is left: its search goes on, and its results stay for the return.
export function leaveSearch() {
  shown = false;
  SR.scrollY = window.scrollY;
}

/// Opens the page and searches Soulseek for [query].
export function searchOnline(query) {
  SR.scrollY = 0;
  if (!onPage()) go('search');
  if (String(query || '').trim()) runQuery(String(query).trim());
}

function initRecent() {
  const sq = $('searchQ'), drop = $('searchSug'), gh = ghostText(sq);
  let list = [], sel = -1;
  const close = () => { sel = -1; list = []; drop.hidden = true; drop.replaceChildren(); gh.set(''); sq.setAttribute('aria-expanded', 'false'); };
  const run = q => { sq.value = q; SR.q = q; close(); runSearch(); };
  const fillIn = q => {
    sq.value = q; sel = -1;
    sq.dispatchEvent(new Event('input', {bubbles: true}));
    const end = q.length; sq.setSelectionRange(end, end);
  };
  function suggest() {
    // Before a search the page lists them itself.
    const listed = !sq.value.trim() && $('searchBody').querySelector('.recent-chips');
    list = document.activeElement === sq && !listed ? matchingRecent(sq.value, recents(), 6) : [];
    if (sel >= list.length) sel = -1;
    drop.hidden = !list.length;
    sq.setAttribute('aria-expanded', String(!!list.length));
    drop.replaceChildren(...(list.length ? [el('div', {class: 'omni-group'}, 'Recent searches'),
      ...list.map((q, i) => recentRow(q, {on: i === sel, id: 'sug-' + i, onPick: run}))] : []));
    if (sel >= 0) sq.setAttribute('aria-activedescendant', 'sug-' + sel); else sq.removeAttribute('aria-activedescendant');
    gh.set(completionFor(sq.value, recents()));
  }
  sq.setAttribute('role', 'combobox');
  sq.setAttribute('aria-autocomplete', 'both');
  sq.setAttribute('autocomplete', 'off');
  sq.addEventListener('focus', () => { suggest(); });
  sq.addEventListener('input', () => { sel = -1; suggest(); });
  sq.addEventListener('blur', () => setTimeout(() => { if (document.activeElement !== sq) close(); }, 120));
  sq.addEventListener('keydown', e => {
    const open = !drop.hidden && list.length;
    if (e.key === 'ArrowDown' && open) { e.preventDefault(); sel = (sel + 1) % list.length; suggest(); }
    else if (e.key === 'ArrowUp' && open) { e.preventDefault(); sel = sel <= 0 ? list.length - 1 : sel - 1; suggest(); }
    else if (e.key === 'Tab' && !e.shiftKey && (gh.rest || (open && sel >= 0))) {
      e.preventDefault();
      if (!gh.accept()) fillIn(list[sel]);
    }
    else if (e.key === 'ArrowRight' && gh.rest && sq.selectionStart === sq.value.length) { e.preventDefault(); gh.accept(); }
    else if (e.key === 'Enter') { e.preventDefault(); if (open && sel >= 0) run(list[sel]); else { close(); runSearch(); } }
    else if (e.key === 'Escape' && open) { e.preventDefault(); e.stopPropagation(); close(); }
  });
}

export function initSearch() {
  onSoulseek(draw);
  $('searchSort').replaceChildren(...SORTS.map(([v, l]) => el('option', {value: v}, l)));
  $('slskStatusBtn').addEventListener('click', openSoulseek);
  $('searchQ').addEventListener('input', e => {
    SR.q = e.target.value;
    if (SR.q.trim() || !SR.rowsFor && !SR.error) return;
    // Cleared: back to the recent searches.
    runs++;
    forgetSearch();
    draw();
  });
  initRecent();
  $('searchGo').addEventListener('click', runSearch);
  const pick = (id, event, set) => $(id).addEventListener(event, e => { set(e.target); saveRf(); draw(); loadRows(); });
  pick('searchSort', 'change', t => { RF.sort = t.value; });
  pick('searchHideOwned', 'change', t => { RF.hideOwned = t.checked; });
  pick('slskFormat', 'change', t => { RF.format = t.value; });
  pick('slskMinBr', 'change', t => { RF.minBr = +t.value || 0; });
  pick('slskLossless', 'change', t => { RF.lossless = t.checked; });
  pick('slskFree', 'change', t => { RF.freeSlot = t.checked; });
  $('slskView').addEventListener('click', e => {
    const v = e.target.closest('[data-v]')?.dataset.v;
    if (!v || v === RF.view) return;
    RF.view = v;
    saveRf();
    draw();
    loadRows();
  });
  let timer = null;
  $('searchFilter').addEventListener('input', e => {
    SR.filterText = e.target.value;
    clearTimeout(timer);
    timer = setTimeout(loadRows, 200);
  });
  $('searchFilters').addEventListener('click', () => {
    SR.filtersOpen = !SR.filtersOpen;
    draw();
    if (SR.filtersOpen) $('searchFilter').focus();
  });
  $('searchRefineClear').addEventListener('click', clearRefine);
  $('searchSelect').addEventListener('click', () => {
    if (SR.selecting) { endSelection(); return; }
    SR.selecting = true;
    draw();
  });
  window.addEventListener('scroll', () => { if (onPage()) SR.scrolled = window.scrollY > 8; }, {passive: true});
}
''';
