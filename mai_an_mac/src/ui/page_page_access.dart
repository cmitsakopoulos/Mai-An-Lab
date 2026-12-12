/// Settings → Other devices (`/js/page_access.js`, 5.0 B2): opens this page
/// to browsers on other devices, makes sign-in codes, and lists the
/// signed-in browsers so any can be signed out.
const uiPageAccessJs = r'''
import {$, el, fill, badge, btn, post, get, notify, sw, copyText, remote} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

let rev = null, info = null, loading = false, code = null, codeTimer = 0;

/// Called with every state: fetches again when access or sign-ins changed.
export function renderPageAccess(s) {
  const p = s.page || {on: false, rev: 0};
  const key = p.on + ':' + p.rev;
  if (key !== rev && !loading) load(key);
}

async function load(key) {
  loading = true;
  try { info = await get('/api/page'); rev = key; } catch (_) { /* next state tries again */ } finally { loading = false; draw(); }
}

const when = iso => { const t = Date.parse(iso); return isNaN(t) ? '' : new Date(t).toLocaleDateString([], {month: 'short', day: 'numeric'}); };

function draw() {
  if (!info) return;
  sw('pageOn', info.on);
  fill('pageRight', info.on ? badge('On', 'ok') : badge('Off'));
  if (!info.on) { fill('pageBody'); return; }
  const list = info.sessions || [];
  fill('pageBody',
    el('div', {class: 'row', style: 'gap:10px;padding:12px 0;flex-wrap:wrap'},
      code
        ? el('div', {class: 'grow'},
            el('div', {class: 'mono', style: 'font-size:22px;letter-spacing:.18em;font-weight:600'}, code.code.slice(0, 4) + ' ' + code.code.slice(4)),
            el('div', {class: 'tiny mute'}, 'Type it on the other device within ' + code.minutes + ' minutes. It works once.'),
            info.urls && info.urls.length ? el('div', {class: 'tiny mute'}, 'Open ' + info.urls.join(' or ') + ' there.') : null)
        : el('div', {class: 'grow small mute'}, 'A code lets one more browser in.'),
      btn(code ? 'Another code' : 'New code', newCode, code ? 'ghost' : '', 'plus'),
      code && info.urls && info.urls.length ? btn('Copy link', () => copyText(info.urls[0] + '/signin?code=' + code.code, 'Copied: it works once'), 'ghost', 'copy') : null),
    el('div', {class: 'small', style: 'font-weight:600;padding-top:6px'}, list.length ? 'Signed in' : 'No browser is signed in'),
    ...list.map(x => el('div', {class: 'row', style: 'gap:8px;padding:6px 0'},
      el('div', {class: 'grow'}, el('div', {}, x.name + (x.id === info.mine ? ' (this one)' : '')),
        el('div', {class: 'tiny mute'}, 'Since ' + when(x.created) + ' · last used ' + when(x.seen))),
      btn('Sign out', () => signOut(x), 'ghost small'))),
    list.length > 1 ? el('div', {style: 'padding-top:8px'}, btn('Sign out every browser', signOutAll, 'ghost small danger')) : null);
}

async function newCode() {
  const r = await post('/api/page/code');
  if (!r._ok) return;
  code = r;
  clearTimeout(codeTimer);
  codeTimer = setTimeout(() => { code = null; draw(); }, r.minutes * 60e3);
  draw();
}

async function signOut(x) {
  const mine = x.id === info.mine;
  if (mine && !await confirmPrompt({title: 'Sign out this browser?', message: 'You will need a new code to come back.', confirm: 'Sign out'})) return;
  const r = await post('/api/page/signout', {id: x.id});
  if (r._ok) { info = r; draw(); notify(x.name + ' is signed out'); }
  if (mine) location.replace('/');
}

async function signOutAll() {
  const ok = await confirmPrompt({title: 'Sign out every browser?', message: 'Each one needs a new code to open this page again' + (remote ? ', this one too.' : '.'), confirm: 'Sign out all', danger: true});
  if (!ok) return;
  const r = await post('/api/page/signout', {all: true});
  if (r._ok) { info = r; code = null; draw(); notify('Every browser is signed out'); }
  if (remote) location.replace('/');
}

async function toggle(e) {
  const on = e.target.checked;
  if (on) {
    const ok = await confirmPrompt({
      title: 'Open this page to other devices?',
      message: 'Browsers on your network, or on a phone linked from afar, can open it at the port the phone uses. Each one signs in once with a code; until then it sees only the sign-in. Whoever signs in can do everything this page does.',
      confirm: 'Open it',
    });
    if (!ok) { e.target.checked = false; return; }
  } else if (remote) {
    const ok = await confirmPrompt({title: 'Close this page to other devices?', message: 'This browser loses it too. Switching it back on needs the computer itself.', confirm: 'Close it', danger: true});
    if (!ok) { e.target.checked = true; return; }
  }
  const r = await post('/api/page/remote', {on});
  if (!r._ok) { e.target.checked = !on; return; }
  info = r; if (!on) code = null; draw();
  notify(on ? 'Other devices can sign in now' : 'Only this computer opens the page now');
}

export function initPageAccess() {
  $('pageOn').addEventListener('change', toggle);
}
''';
