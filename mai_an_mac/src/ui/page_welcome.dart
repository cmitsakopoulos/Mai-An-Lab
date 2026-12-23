/// The Companion's first run (`/js/pages/welcome.js`, PLAN_ONBOARDING C2).
///
/// One calm full-page flow over the control page while the server says
/// `first_run`: welcome, your music, how it syncs, your phone, notifications,
/// done. Every step can be skipped; Skip set-up ends it. Done is saved by the
/// Companion (`/api/firstrun/done`), not the browser. Home's own cards
/// (Add your music, Pair your phone, Notifications are off) stay for later.
const uiPageWelcomeJs = r'''
import {app} from '/js/state.js';
import {post, el, icon, btn, qrPair} from '/js/core.js';
import {addLocation} from '/js/library_files.js';

const PROJECT = 'https://cmitsakopoulos.github.io/projects/mai-an/';
const REPO = 'https://github.com/cmitsakopoulos/Mai-An-Lab';

const W = {step: null, sig: '', root: null, paired: false, done: false};

/// The step on screen, by name, so a reload carries on where it was.
const STEP_KEY = 'maian.welcome.step';
const saved = () => { try { return localStorage.getItem(STEP_KEY); } catch (_) { return null; } };
const remember = at => { try { at ? localStorage.setItem(STEP_KEY, at) : localStorage.removeItem(STEP_KEY); } catch (_) {} };

/// The steps for this Companion: notifications only when the Mac can say
/// they're off. A server asks only how it syncs (5.3 H2).
function steps(s) {
  if (s.role === 'server') return ['sync'];
  const n = s.notifications;
  return ['welcome', 'music', 'sync', 'phone', ...(n && n.off ? ['notifications'] : []), 'done'];
}

const phonePaired = s => !!(app.live || s.last_client);

export function renderWelcome(s) {
  if (!s.first_run || W.done) {
    if (W.root) { W.root.remove(); W.root = null; document.body.classList.remove('welcoming'); }
    return;
  }
  const list = steps(s);
  if (W.step === null) W.step = Math.max(0, list.indexOf(saved()));
  W.step = Math.min(W.step, list.length - 1);
  const at = list[W.step];
  remember(at);
  // The phone step moves on by itself once a phone pairs.
  if (at === 'phone' && phonePaired(s) && !W.paired) {
    W.paired = true;
    setTimeout(() => { if (list[W.step] === 'phone') next(); }, 1200);
  }
  const c = s.catalogue || {};
  const sig = [W.step, list.length, at === 'music' ? c.folders : '',
    at === 'sync' ? (s.layout || {}).choice + '|' + !!s.services.low_power : '',
    at === 'phone' ? [s.pin, (s.ips || []).join(','), phonePaired(s), JSON.stringify((s.remote || {}).pairing || null), (s.remote || {}).available] : '',
  ].join('|');
  if (sig === W.sig && W.root) return;
  W.sig = sig;
  if (!W.root) {
    W.root = el('div', {class: 'welcome', id: 'welcome', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Set up Mai An Companion'});
    document.body.append(W.root);
    document.body.classList.add('welcoming');
  }
  const body = PAGES[at](s);
  const last = W.step === list.length - 1;
  W.root.replaceChildren(el('div', {class: 'wl-frame'},
    el('div', {class: 'wl-top'},
      el('div', {class: 'wl-dots', 'aria-label': 'Step ' + (W.step + 1) + ' of ' + list.length},
        list.map((_, i) => el('span', {class: i === W.step ? 'on' : i < W.step ? 'past' : ''}))),
      last ? null : btn('Skip set-up', finish, 'ghost wl-skip')),
    el('div', {class: 'wl-body'}, body.content),
    el('div', {class: 'wl-foot'},
      W.step > 0 ? btn('Back', () => { W.step--; W.sig = ''; renderWelcome(app.S); }, 'ghost') : el('span'),
      el('div', {class: 'btns'},
        body.skip ? btn(body.skip, next, 'ghost') : null,
        btn(body.main || (last ? 'Open Companion' : 'Continue'), body.onMain || (last ? finish : next), 'primary')))));
  const focus = W.root.querySelector('.wl-foot .primary');
  if (focus) focus.focus({preventScroll: true});
}

function next() {
  W.step++;
  W.sig = '';
  renderWelcome(app.S);
}

async function finish() {
  W.done = true;
  remember(null);
  renderWelcome(app.S);
  await post('/api/firstrun/done');
}

const frame = (ic, title, text, ...kids) => [
  el('div', {class: 'wl-icon'}, icon(ic)),
  el('h2', {}, title),
  el('p', {class: 'wl-text'}, text),
  ...kids,
];

const done = text => el('div', {class: 'wl-ok'}, icon('check'), text);

const links = () => el('div', {class: 'wl-links'},
  el('a', {href: PROJECT, target: '_blank', rel: 'noopener noreferrer'}, icon('globe'), 'Project page'),
  el('a', {href: REPO, target: '_blank', rel: 'noopener noreferrer'}, icon('external'), 'GitHub'));

const PAGES = {
  welcome: () => ({
    main: 'Get started',
    content: frame('wave', 'Welcome to Mai An Companion',
      'It keeps your library on this computer, plays it, and links it with your phone and your household. A few short steps set it up; each can be skipped and changed later.',
      el('div', {class: 'wl-note'}, 'To learn what else Mai-An can do:'), links()),
  }),
  music: s => {
    const n = (s.catalogue || {}).folders || 0;
    return {
      skip: n ? null : 'Skip',
      content: frame('folder', 'Your music',
        'Add the folders or drives that hold your music. Their songs join the library, play here, and stream to your other devices.',
        n ? done(n === 1 ? 'One folder added.' : n + ' folders added.') : null,
        el('div', {class: 'btns'}, btn(n ? 'Add another…' : 'Add a folder or drive…', () => addLocation(), n ? 'ghost' : '', 'folder'))),
    };
  },
  // Sync this computer (5.3 H2). A server sees only this step, until it is
  // answered; turning a Companion into the server asks the same question.
  sync: s => {
    // A server shows this only until it is answered, so nothing is
    // picked yet, and picking closes it.
    const server = s.role === 'server';
    const now = server ? null : (s.layout || {}).choice || 'independent';
    const pick = async k => {
      const r = await post('/api/layout', {choice: k});
      if (r._ok) { W.sig = ''; renderWelcome(app.S); }
    };
    const choice = (k, title, text) => el('button', {class: 'wl-choice' + (now === k ? ' on' : ''), 'aria-pressed': String(now === k), onclick: () => pick(k)},
      el('div', {class: 't'}, title), el('div', {class: 'x'}, text));
    // Low power (5.3) is offered where it matters most: on the server.
    const low = el('input', {type: 'checkbox', checked: !!s.services.low_power, 'aria-label': 'Low power', onchange: async e => {
      const r = await post('/api/service', {name: 'low_power', on: e.target.checked});
      if (!r._ok) e.target.checked = !e.target.checked;
    }});
    const power = server ? el('label', {class: 'opt', style: 'cursor:pointer;border-top:0;text-align:left'},
      el('div', {}, el('div', {class: 't'}, 'Low power'),
        el('div', {class: 'x'}, 'For a small or battery-run computer. It only syncs the library and sends and receives songs; analysis, conversions and file checks wait. Switch it later here or from the phone.')),
      el('span', {class: 'switch'}, low, el('span', {}))) : null;
    return {
      main: server ? 'Decide later' : null,
      content: frame('refresh', server ? 'How the server syncs' : 'How this computer syncs',
        server
          ? 'A server usually mirrors every song, so the other devices can stream any of them from it. Pick what fits; Settings can change it later.'
          : 'Every device sees every song. Pick which files this computer holds; Settings can change it later.',
        power,
        el('div', {class: 'wl-choices', role: 'group', 'aria-label': 'Sync this computer'},
          choice('mirror', 'Mirror', 'Every song, as the original file.'),
          choice('lower', 'Mirror at lower res', 'Every song, converted smaller (AAC 256 at first).'),
          choice('independent', 'Independent', 'What you add here and the songs you mark. The rest streams.')),
        server ? el('div', {class: 'wl-note'}, 'Picking one opens the control page.') : null),
    };
  },
  phone: s => {
    if (phonePaired(s)) {
      return {content: frame('phone', 'Your phone', 'Your phone and this computer now share one library.', done('Paired with ' + (s.last_client || 'your phone') + '.'))};
    }
    return {
      skip: 'Skip',
      content: frame('phone', 'Your phone',
        'Pair the Mai-An app on your Android phone. On the phone: Hub → Devices & Sync → Add a computer, then enter this PIN.',
        el('div', {class: 'pinbox'}, String(s.pin).split('').map(d => el('span', {}, d))),
        el('div', {class: 'small mute'}, 'Or by hand: ', el('span', {class: 'mono'}, (s.ips || []).length ? s.ips.map(i => i + ':' + s.port).join('  ·  ') : 'no network')),
        qrPair(s),
        el('div', {class: 'wl-note'}, 'This step moves on by itself once the phone pairs.')),
    };
  },
  notifications: () => ({
    skip: 'Not now',
    main: 'Open System Settings',
    onMain: () => { post('/api/notifications/open'); next(); },
    content: frame('bell', 'Notifications',
      'Mai An Companion tells you when transfers finish and when something needs you, only as macOS notifications. They are off for it now.'),
  }),
  done: () => ({
    content: frame('check', 'You’re all set',
      'Everything else, from Soulseek to friends and the household, is explained on the project page.',
      links()),
  }),
};
''';
