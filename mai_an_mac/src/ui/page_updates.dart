/// Updates & App Builder page module (`/js/pages/updates.js`).
const uiPageUpdatesJs = r'''
import {app} from '/js/state.js';
import {
  $, post, el, icon, size, agoMs, clock, when, pctOf, sw, fill, badge, empty,
  notice, item, btn, more, copyText, saveLater, linked, ver, notify, go,
} from '/js/core.js';
import {confirmPrompt, choosePath} from '/js/components.js';
import {revealItem} from '/js/core.js';

const advKey = 'maian.updates.advanced';
let advForced = false;
let draftDirty = false, offerDirty = false;
let buildLines = -1, buildFirst = '';
let histAll = false;

/// One line for a part that needs nothing (5.3 fixes T4): what the phone
/// runs, and a quiet note. The steps and details show only while a build
/// is on its way.
function upLine(tone, title, sub) {
  return el('div', {class: 'upd-line'}, el('span', {class: 'upd-dot ' + (tone || '')}, icon(tone === 'ok' ? 'check' : 'clock')),
    el('div', {class: 'grow', style: 'min-width:0'}, el('b', {class: 'ell'}, title), sub ? el('small', {class: 'ell'}, sub) : null));
}

const offeredText = u => 'Offering ' + (u.target === 'engine' ? 'Soulseek engine ' : '') + u.version_name + ' (' + u.version_code + ') to the phone';
const saveDraft = saveLater(async v => { await post('/api/update/draft-notes', {text: v}); draftDirty = false; }, 600);
const saveOffer = saveLater(async v => { await post('/api/update/notes', {text: v}); offerDirty = false; $('offerNotesState').textContent = 'Saved · the phone sees it on its next check'; }, 800);

function pipeline(onPhone, offered, offeredSub) {
  return el('div', {class: 'pipe'},
    el('div', {class: 'end'}, el('div', {class: 'l'}, 'On the phone'), el('div', {class: 'v ell'}, onPhone || '—')),
    el('div', {class: 'arrow'}, icon('arrow')),
    el('div', {class: 'end'}, el('div', {class: 'l'}, 'Offered'), el('div', {class: 'v ell'}, offered || 'Nothing'), offeredSub ? el('div', {class: 'tiny mute'}, offeredSub) : null));
}

function stepsFor(st) {
  const installed = st === 'installed', failed = st === 'failed' || st === 'declined';
  const idx = installed ? 3 : st === 'installing' ? 2 : (st === 'downloading' || st === 'downloaded') ? 1 : 0;
  const steps = el('div', {class: 'steps'});
  ['Offered', 'Downloaded', 'Installing', 'Installed'].forEach((l, i) => {
    if (i) steps.append(el('div', {class: 'link'}));
    const cls = failed && i === idx + 1 ? 'fail' : i < idx || (i === idx && installed) ? 'done' : i === idx ? 'now' : '';
    steps.append(el('div', {class: 'step ' + cls}, el('i', {}, i < idx || (installed && i === 3) ? '✓' : failed && i === idx + 1 ? '✕' : String(i + 1)), l));
  });
  return steps;
}

function servedBar(sv_) {
  if (!sv_ || sv_.done || sv_.error) return sv_ && sv_.error ? notice('warn', 'alert', sv_.error) : null;
  const b = el('div', {class: 'bar blue', style: 'margin-top:6px'}, el('i', {})); b.firstChild.style.width = pctOf(sv_.got ?? sv_.sent, sv_.total) + '%';
  return el('div', {style: 'margin:4px 0 10px'}, el('div', {class: 'row between small'}, el('span', {}, 'Downloading to ' + (sv_.device || 'the phone')), el('span', {class: 'mute num'}, size(sv_.got ?? sv_.sent) + ' of ' + size(sv_.total))), b);
}

// Build a new version from the header: no need to open Advanced. Without a
// project yet, it opens Advanced at the builder to choose one.
function buildButton(s) {
  const b = s.build, running = b.phase === 'running' || b.phase === 'publishing';
  if (running) { const x = btn(b.phase === 'publishing' ? 'Offering…' : 'Building…', showBuilder, 'ghost', 'wrench'); return x; }
  return btn('Rebuild', b.project ? startBuild : showBuilder, 'ghost', 'wrench');
}
function showBuilder() {
  $('updAdv').open = true;
  $('buildCard').scrollIntoView({behavior: 'smooth', block: 'start'});
}
async function startBuild() {
  const ok = await confirmPrompt({
    title: 'Build a new version?',
    message: 'Builds the phone app from ' + (app.S.build.project || 'the project').split('/').pop() + ' on this computer and offers it to the phone, which asks before installing.' + (app.S.build.last_ms ? ' Usually takes about ' + clock(app.S.build.last_ms) + '.' : ''),
    confirm: 'Build',
    cancel: 'Cancel',
  });
  if (!ok) return;
  $('buildOut').open = false;
  await post('/api/build/start');
  showBuilder();
}

export async function chooseApk() {
  const picked = await choosePath({title: 'The Mai An (or Soulseek engine) APK to offer', files: true, ext: ['apk'], memo: 'apk'});
  if (!picked) return;
  const r = await post('/api/update/choose', {path: picked[0]});
  if (r.update) notify(offeredText(r.update));
}

async function chooseInto(url, title, memo) {
  const path = await choosePath({title, memo});
  if (path) await post(url, {path});
}

// The Companion's own update lives in Settings (it restarts this app); the
// Updates tab only points at it, so every update is found in one place.
function renderCompanionNote(s) {
  const cu = s.companion_update, busy = cu && cu.phase && cu.phase !== 'idle';
  const show = cu && (busy || (cu.available && !cu.why_not));
  fill('cuNote', show ? notice('acc', 'box', busy ? 'Updating the Companion to ' + cu.latest + '…' : 'Companion ' + cu.latest + ' is out. This computer runs v' + s.version + '.',
    btn(busy ? 'Show' : 'Update…', () => go('settings/selfupdate'), 'ghost')) : null);
  $('cuNote').style.marginBottom = show ? '12px' : '';
}

export function renderUpdates(s) {
  const live = app.live;
  renderCompanionNote(s);
  const u = s.update, c = u.current;
  if (['running', 'publishing', 'failed'].includes(s.build.phase) && !$('updAdv').open && !advForced) { advForced = true; $('updAdv').open = true; }
  if (!['running', 'publishing', 'failed'].includes(s.build.phase)) advForced = false;
  sw('auto', u.auto);
  $('watchText').textContent = u.watch_error ? 'Could not read the last build: ' + u.watch_error : u.watch_dir ? (u.auto ? 'Watching ' : 'Paused · ') + u.watch_dir : 'Choose the folder flutter build apk writes to';
  const e = s.engine_update;
  $('engWatchText').textContent = e.watch_error ? 'Could not offer the last engine build: ' + e.watch_error : e.watch_dir ? (u.auto ? 'Watching ' : 'Paused · ') + e.watch_dir : 'Choose the engine project';
  const onPhone = live && live.app_version ? ver(live.app_version) : (s.health.latest && s.health.latest.app && s.health.latest.app.version ? ver(s.health.latest.app.version) : null);
  // The phone reporting this exact build counts as installed, as for the engine.
  const runsOffer = c && live && live.app_version === c.version_name + '+' + c.version_code;
  const st = runsOffer ? 'installed' : (u.phone && u.phone.state) || '';
  if (!c) {
    fill('updBody', upLine('', onPhone ? 'The phone runs ' + onPhone : 'Not seen on the phone yet', 'Nothing on offer. New builds in the watched folder are offered on their own.'));
    fill('updRight', buildButton(s), btn('Choose APK…', chooseApk, 'ghost'));
  } else {
    let note = linked(s) ? 'The phone is live: it sees it right away and asks before installing.' : 'The phone sees it on its next check (every 15 s while Mai An is open) and asks before installing.';
    if (st === 'installed') note = ((u.phone && u.phone.device) || 'The phone') + ' runs this build.';
    else if (st === 'declined') note = 'Declined on the phone. Send again to ask once more.';
    else if (st === 'failed') note = 'Install failed: ' + (u.phone.error || 'unknown error');
    else if (st === 'installing') note = 'Waiting for the install to be confirmed on the phone.';
    const wrongPkg = live && live.app_package && live.app_package !== c.package;
    if (wrongPkg) note = 'This APK is ' + c.package + ' but the phone runs ' + live.app_package + ': it won\'t be offered.';
    if (st === 'installed' && !wrongPkg) fill('updBody', upLine('ok', 'Up to date · ' + c.version_name + ' (' + c.version_code + ')',
      [note, c.debuggable ? 'debug' : 'release', size(c.size), 'built ' + agoMs(c.published_at)].join(' · ')));
    else fill('updBody', pipeline(onPhone, c.version_name + ' (' + c.version_code + ')', [c.debuggable ? 'debug' : 'release', size(c.size), agoMs(c.published_at)].join(' · ')),
      stepsFor(st), servedBar(u.served),
      el('div', {class: 'small ' + (st === 'failed' ? '' : 'mute'), style: st === 'failed' ? 'color:var(--bad)' : ''}, note),
      el('dl', {class: 'kv', style: 'margin-top:12px'}, el('dt', {}, 'Package'), el('dd', {class: 'mono'}, c.package), el('dt', {}, 'From'), el('dd', {}, (c.file_name || 'APK') + ' · ' + c.source), el('dt', {}, 'SHA-256'), el('dd', {class: 'mono', title: c.sha256}, c.sha256.slice(0, 20) + '…')));
    fill('updRight', buildButton(s), st !== 'installed' ? btn('Send again', () => post('/api/update/resend'), 'ghost', 'down') : null, more([revealItem(() => post('/api/update/reveal')), {label: 'Replace with another APK…', icon: 'box', run: chooseApk},
      {label: 'Copy SHA-256', icon: 'check', run: () => copyText(c.sha256, 'SHA-256 copied')}, '-',
      {label: 'Withdraw the offer', icon: 'undo', danger: true, run: () => post('/api/update/withdraw')}], 'More for the app build'));
  }
  renderNotes(s);
  const ec = e.current, est = (e.phone && e.phone.state) || '';
  const eOn = live && live.engine_version ? ver(live.engine_version) : (s.health.latest && s.health.latest.app && s.health.latest.app.engine ? ver(s.health.latest.app.engine) : null);
  if (!ec) {
    fill('engBody', upLine('', eOn ? 'The phone runs ' + eOn : 'Not seen on the phone yet', 'Nothing on offer. It ships with the app: one update installs both.'));
    fill('engRight');
  } else {
    const keyOk = !e.app_signer || !ec.signer || e.app_signer === ec.signer;
    const installed = est === 'installed' || (live && live.engine_version === ec.version_name + '+' + ec.version_code);
    let note = 'Offered with the app: the phone installs it in the same update. It can\'t update while Soulseek is online.';
    if (installed) note = (e.phone && e.phone.device || 'The phone') + ' runs this engine.';
    else if (est === 'failed') note = 'Install failed: ' + (e.phone.error || 'unknown error');
    else if (est === 'declined') note = 'Declined on the phone.';
    if (installed && keyOk) fill('engBody', upLine('ok', 'Up to date · ' + ec.version_name + ' (' + ec.version_code + ')', [note, size(ec.size), 'built ' + agoMs(ec.published_at)].join(' · ')));
    else fill('engBody', pipeline(eOn, ec.version_name + ' (' + ec.version_code + ')', [size(ec.size), agoMs(ec.published_at)].join(' · ')),
      stepsFor(installed ? 'installed' : est), servedBar(e.served),
      keyOk ? el('div', {class: 'small mute'}, note) : notice('bad', 'alert', 'Signed with a different key than the app: the phone will refuse it. Rebuild the engine with ~/.android/debug.keystore.'),
      el('dl', {class: 'kv', style: 'margin-top:12px'}, el('dt', {}, 'From'), el('dd', {}, (ec.file_name || 'APK') + ' · ' + ec.source), el('dt', {}, 'Signing key'), el('dd', {class: 'mono', title: ec.signer || ''}, ec.signer ? ec.signer.slice(0, 20) + '…' : 'unsigned')));
    fill('engRight', !installed ? btn('Send again', () => post('/api/update/resend', {target: 'engine'}), 'ghost', 'down') : null, more([revealItem(() => post('/api/update/reveal', {target: 'engine'})), '-',
      {label: 'Withdraw the offer', icon: 'undo', danger: true, run: () => post('/api/update/withdraw', {target: 'engine'})}], 'More for the engine build'));
  }
  renderBuild(s);
  const OUT = {installed: ['ok', 'check', 'Installed'], failed: ['bad', 'x', 'Failed'], declined: ['warn', 'x', 'Declined'], replaced: ['', 'undo', 'Replaced'], withdrawn: ['', 'undo', 'Withdrawn']};
  const all = s.update_history || [], hist = histAll ? all : all.slice(0, 5);
  fill('updHistRight', all.length > 5 ? btn(histAll ? 'Show fewer' : 'Show all ' + all.length, () => { histAll = !histAll; renderUpdates(app.S); }, 'ghost') : null);
  fill('updHistory', hist.length ? hist.map(h => {
    const o = OUT[h.outcome] || ['', 'clock', 'On offer'];
    return item(o[0], h.target === 'engine' ? 'box' : 'phone', (h.target === 'engine' ? 'Soulseek engine ' : 'Mai An ') + h.version_name + ' (' + h.version_code + ')',
      [when(h.at), h.source, size(h.size), h.outcome_at ? o[2].toLowerCase() + ' ' + agoMs(h.outcome_at) : null].filter(Boolean).join(' · ') + (h.notes ? ' — ' + h.notes.split('\n')[0] : ''),
      badge(o[2], o[0] === 'ok' ? 'ok' : o[0] === 'bad' ? 'bad' : o[0] === 'warn' ? 'warn' : h.outcome ? '' : 'acc'),
      more(() => [h.notes ? {label: 'Copy what\'s new', icon: 'list', run: () => copyText(h.notes, 'Notes copied')} : null,
        h.sha256 ? {label: 'Copy SHA-256', icon: 'check', run: () => copyText(h.sha256, 'SHA-256 copied')} : null,
        !h.outcome && h === all.find(x => !x.outcome && x.target === h.target) ? '-' : null,
        !h.outcome && h === all.find(x => !x.outcome && x.target === h.target) ? {label: 'Withdraw the offer', icon: 'undo', danger: true, run: async () => {
          const ok = await confirmPrompt({
            title: 'Withdraw build offer?',
            message: 'Stop offering this build to the phone?',
            confirm: 'Withdraw',
            cancel: 'Cancel',
            danger: true,
          });
          if (ok) post('/api/update/withdraw', {target: h.target});
        }} : null], 'More for this build'));
  }) : empty(null, 'No builds offered yet', 'Each build offered to the phone, and what became of it, shows here.'));
}

function renderNotes(s) {
  const d = $('draftNotes');
  if (!draftDirty && document.activeElement !== d && d.value !== (s.update.draft_notes || '')) d.value = s.update.draft_notes || '';
  const c = s.update.current;
  const live = app.live;
  const st = c && live && live.app_version === c.version_name + '+' + c.version_code ? 'installed' : (s.update.phone && s.update.phone.state) || '';
  $('offerNotesBox').hidden = !c || st === 'installed';
  const o = $('offerNotes');
  if (c && !offerDirty && document.activeElement !== o && o.value !== (c.notes || '')) o.value = c.notes || '';
}

function renderBuild(s) {
  const b = s.build, running = b.phase === 'running' || b.phase === 'publishing';
  $('buildProj').textContent = b.project ? (b.project.split('/').pop() + (b.version ? '  ·  version ' + b.version : '')) : 'No Flutter project chosen';
  $('buildPath').textContent = b.project || 'Choose the folder with the app\'s pubspec.yaml';
  sw('optArm', b.arm64); sw('optBump', b.bump); sw('optRust', b.rust);
  $('optArm').disabled = $('optBump').disabled = $('optRust').disabled = $('buildPick').disabled = running;
  $('rustStale').textContent = b.rust_stale === true ? ' · changed, will rebuild' : '';
  $('buildRun').hidden = !running; $('buildBtns').hidden = running;
  $('buildGo').disabled = !b.project;
  $('buildHint').textContent = b.last_ms ? 'Usually takes about ' + clock(b.last_ms) : 'The first build can take a few minutes';
  fill('buildRight', running ? badge(b.phase === 'publishing' ? 'Offering' : 'Building', 'acc') : b.phase === 'done' ? badge('Built', 'ok') : b.phase === 'failed' ? badge('Failed', 'bad') : null);
  tickBuild();
  const took = b.ended_at && b.started_at ? ' in ' + clock(b.ended_at - b.started_at) : '';
  fill('buildResult', b.phase === 'done' ? notice('acc', 'check', 'Built ' + b.built + took + ' and offered to the phone.') : b.phase === 'failed' ? notice('bad', 'alert', b.error || 'The build failed') : b.phase === 'cancelled' ? el('div', {class: 'small mute'}, 'Build cancelled.') : null, b.key_missing ? notice('warn', 'alert', b.key_missing) : null);
  const first = b.lines[0] || '';
  if (b.lines.length !== buildLines || first !== buildFirst) {
    const L = $('buildLog'), stick = L.scrollTop + L.clientHeight >= L.scrollHeight - 8;
    L.replaceChildren(...(b.lines.length ? b.lines.map(l => el('div', {}, l)) : [el('div', {class: 'faint'}, 'Nothing built yet.')]));
    if (stick) L.scrollTop = L.scrollHeight;
    if (b.phase === 'failed' && buildLines !== -1) $('buildOut').open = true;
    buildLines = b.lines.length; buildFirst = first;
  }
}

function tickBuild() {
  if (!app.S || document.hidden || document.body.dataset.page !== 'tools' || $('sec-updates').closest('[hidden]')) return;
  const b = app.S.build;
  if (b.phase !== 'running' && b.phase !== 'publishing') return;
  const t = Date.now() - b.started_at, bar = $('buildBar');
  if (b.phase === 'running' && b.last_ms) { bar.className = 'bar'; bar.firstChild.style.width = Math.min(95, t / b.last_ms * 100) + '%'; }
  else { bar.className = 'bar indet'; bar.firstChild.style.width = ''; }
  const last = b.lines.length ? b.lines[b.lines.length - 1] : '';
  $('buildText').textContent = (b.phase === 'publishing' ? 'Offering to the phone…' : 'Building ' + clock(t)) + (b.phase === 'running' && last ? '  ·  ' + last.slice(0, 90) : '');
}

export function initUpdates() {
  $('updAdv').open = localStorage.getItem(advKey) === '1';
  $('updAdv').addEventListener('toggle', () => localStorage.setItem(advKey, $('updAdv').open ? '1' : '0'));
  $('draftNotes').addEventListener('input', e => { draftDirty = true; saveDraft(e.target.value); });
  $('offerNotes').addEventListener('input', e => { offerDirty = true; $('offerNotesState').textContent = 'Editing…'; saveOffer(e.target.value); });
  $('gitNotes').addEventListener('click', async () => {
    const r = await post('/api/update/git-notes');
    if (r.text == null) return;
    if (!r.text) { notify('No new commits since the last build'); return; }
    const d = $('draftNotes');
    d.value = d.value.trim() ? d.value.trimEnd() + '\n' + r.text : r.text;
    draftDirty = true; saveDraft(d.value);
  });
  $('auto').addEventListener('change', e => post('/api/update/auto', {on: e.target.checked}));
  $('watchPick').addEventListener('click', () => chooseInto('/api/update/watch-dir', 'Folder with app-release.apk (flutter build apk)', 'watch'));
  $('engWatchPick').addEventListener('click', () => chooseInto('/api/update/engine-watch-dir', 'Soulseek engine project (its signed APK is found inside)', 'engine'));
  $('buildPick').addEventListener('click', () => chooseInto('/api/build/project', 'The Mai An Flutter project (the folder with pubspec.yaml)', 'build'));
  $('optArm').addEventListener('change', e => post('/api/build/option', {name: 'arm64', on: e.target.checked}));
  $('optBump').addEventListener('change', e => post('/api/build/option', {name: 'bump', on: e.target.checked}));
  $('optRust').addEventListener('change', e => post('/api/build/option', {name: 'rust', on: e.target.checked}));
  $('buildGo').addEventListener('click', async () => { $('buildGo').disabled = true; $('buildOut').open = false; await post('/api/build/start'); });
  $('buildCancel').addEventListener('click', () => post('/api/build/cancel'));
  $('apkDrop').addEventListener('click', () => chooseApk());
  $('apkFile').addEventListener('change', e => { app.handleFiles(e.target.files); e.target.value = ''; });
  setInterval(tickBuild, 1000);
}
''';
