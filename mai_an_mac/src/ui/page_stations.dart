/// Stations & Random Walks page module (`/js/pages/stations.js`, Phase B7).
const uiPageStationsJs = r'''
import {app} from '/js/state.js';
import {
  $, get, el, icon, fill, badge, btn, empty, notice, toast, nTracks, go,
} from '/js/core.js';
import {rpcCall, rpcCan} from '/js/rpc.js';

const ST = {
  status: null,
  seed: null, // {p, t, a, al}
  length: 15,
  focused: false,
  maxPerArtist: 2,
  rejected: [], // paths steered away from
  trace: null,
  selectedStep: 0, // 0 = seed, 1..N = step index
  loading: false,
  error: null,
  lastLive: false,
  hoverNode: null,
  screenNodes: [],
};

let findTimer = null;

const PALETTE = ['#ffd60a', '#30d158', '#0a84ff', '#bf5af2', '#ff9f0a', '#40c8e0', '#ff375f', '#5e5ce6'];
function genreColor(genres) {
  const g = (genres && genres[0]) ? String(genres[0]).toLowerCase() : '';
  if (!g) return '#7c7c88';
  let h = 0;
  for (let i = 0; i < g.length; i++) h = (h * 31 + g.charCodeAt(i)) >>> 0;
  return PALETTE[h % PALETTE.length];
}

export function seedStation(track) {
  if (!track || !track.p) return;
  ST.seed = {p: track.p, t: track.t || track.p.split('/').pop(), a: track.a || '', al: track.al || ''};
  ST.rejected = [];
  ST.trace = null;
  ST.selectedStep = 0;
  if ($('stSeedInput')) $('stSeedInput').value = ST.seed.t + (ST.seed.a ? ' — ' + ST.seed.a : '');
  if ($('stFound')) { fill('stFound'); $('stFound').classList.remove('show'); }
  if (document.body.dataset.page !== 'stations') go('stations');
  runWalk();
}

export function renderStations(s) {
  const canWalk = rpcCan(s, 'stations.walk');
  if (canWalk && !ST.lastLive) {
    ST.status = null;
    ST.error = null;
  }
  ST.lastLive = canWalk;

  if ($('stUseNow')) $('stUseNow').hidden = !(app.NP && app.NP.path);

  if (!canWalk) {
    fill('stHeadRight');
    const why = app.live
      ? app.live.name + ' needs an update to run explained station walks over the live link.'
      : 'Connect the phone (or turn on Stay reachable) to explore stations and random walks.';
    fill('stBody', el('div', {class: 'card'}, empty('spark', 'Stations are offline', why)));
    return;
  }

  if (!ST.status && !ST.loading) {
    loadStatus();
  }
  drawStations();
}

async function loadStatus() {
  try {
    ST.status = await rpcCall('stations.status', {}, {timeoutMs: 12000});
    if (document.body.dataset.page === 'stations') drawStations();
  } catch (_) {}
}

async function runWalk() {
  if (!ST.seed || !ST.seed.p) {
    toast('Pick a seed track first');
    return;
  }
  if (!rpcCan(app.S, 'stations.walk')) {
    toast('Connect the phone to run a station walk', {tone: 'bad'});
    return;
  }
  ST.loading = true;
  ST.error = null;
  drawStations();
  try {
    ST.trace = await rpcCall('stations.walk', {
      seed: ST.seed.p,
      length: ST.length,
      focused: ST.focused,
      maxPerArtist: ST.maxPerArtist,
      reject: ST.rejected,
      maxCandidates: 6,
    }, {timeoutMs: 20000});
    ST.selectedStep = ST.trace.steps && ST.trace.steps.length ? 1 : 0;
  } catch (e) {
    ST.error = e.message || 'Could not compute station walk';
    toast(ST.error, {tone: 'bad'});
  } finally {
    ST.loading = false;
    if (document.body.dataset.page === 'stations') drawStations();
  }
}

function walkPaths() {
  if (!ST.trace || !ST.trace.seed) return [];
  return [ST.trace.seed.path, ...(ST.trace.steps || []).map(s => s.path)];
}

function drawStations() {
  const st = ST.status;
  fill('stHeadRight',
    st && st.ready ? badge(st.indexedCount.toLocaleString() + ' tracks · ' + st.artistCount.toLocaleString() + ' artists', 'ok') : null,
    ST.trace && ST.trace.flavour ? badge(ST.trace.flavour, 'acc') : null,
  );

  if (st && !st.ready) {
    fill('stBody', el('div', {class: 'card'}, empty('wave', 'Acoustic graph is not built yet',
      'Run audio analysis on the phone (or offload it to this Mac) to build acoustic coordinates for station walks.')));
    return;
  }

  if (ST.loading) {
    fill('stBody', el('div', {class: 'card'}, empty('spark', 'Walking the artist & genre graph…',
      ST.seed ? 'Seeding from “' + ST.seed.t + '”' : 'Computing walk on the phone.')));
    return;
  }

  if (ST.error) {
    fill('stBody', el('div', {class: 'card'}, notice('bad', 'alert', ST.error)));
    return;
  }

  if (!ST.trace) {
    fill('stBody', el('div', {class: 'card'}, empty('spark', 'Choose a seed track to start a walk',
      'Search any track above (or click Use Now Playing) to trace a deterministic random walk across your library\'s artist and genre graph.')));
    return;
  }

  const tr = ST.trace;
  const steps = tr.steps || [];
  const paths = walkPaths();

  const playBtn = btn('Play this walk', () => app.playPaths(paths, 0, 'Station: ' + tr.seed.title), 'primary', 'play');
  playBtn.disabled = !app.canDo('play_paths');
  const radioBtn = rpcCan(app.S, 'player.start_radio')
    ? btn('Start Radio', () => app.startRadio(tr.seed.path, tr.seed.title), '', 'spark')
    : null;

  const saveBtn = btn('Save as playlist…', e => app.newPlaylistPop(e.currentTarget, paths), '', 'addpl');

  const rejectBar = ST.rejected.length
    ? notice('warn', 'info',
      'Steering away from ' + nTracks(ST.rejected.length) + '.',
      btn('Reset steers', () => { ST.rejected = []; runWalk(); }, 'ghost', 'undo'))
    : null;

  // Canvas card
  const canvas = el('canvas', {class: 'walk-canvas', id: 'walkCanvas', 'aria-label': 'Artist and genre walk graph'});
  const tip = el('div', {class: 'walk-tip', id: 'walkTip', hidden: true});
  const canvasWrap = el('div', {class: 'walk-canvas-wrap'}, canvas, tip);

  const canvasCard = el('div', {class: 'card'},
    el('div', {class: 'head'},
      el('div', {class: 'ico acc'}, icon('spark')),
      el('div', {},
        el('h2', {}, 'Walk from “' + tr.seed.title + '”'),
        el('div', {class: 'sub'}, [tr.seed.artist, tr.flavour ? 'Flavour: ' + tr.flavour : null, steps.length + ' steps'].filter(Boolean).join(' · ')),
      ),
      el('div', {class: 'right'}, playBtn, radioBtn, saveBtn),
    ),
    canvasWrap,
    el('div', {class: 'legend', style: 'margin-top:10px'},
      el('span', {}, el('i', {style: 'background:var(--accent)'}), 'Walk path'),
      el('span', {}, el('i', {style: 'background:var(--blue)'}), 'Collaboration / same act'),
      el('span', {}, el('i', {style: 'background:var(--faint)'}), 'Artist affinity'),
      el('span', {class: 'grow'}),
      el('span', {class: 'tiny mute'}, 'Click any node or step to inspect scores & runner-ups'),
    ),
  );

  // Split: Step list (left) + Explain detail panel (right)
  const stepRows = [
    el('div', {
      class: 'walk-step' + (ST.selectedStep === 0 ? ' on' : ''),
      onclick: () => { ST.selectedStep = 0; drawStations(); },
    },
      el('span', {class: 'ws-idx seed'}, 'S'),
      el('div', {class: 't'},
        el('b', {class: 'ell'}, tr.seed.title),
        el('small', {class: 'ell'}, [tr.seed.artist, (tr.seed.genres || []).slice(0, 3).join(', ')].filter(Boolean).join(' · ')),
      ),
      badge('Seed', 'acc'),
    ),
    ...steps.map(s => el('div', {
      class: 'walk-step' + (ST.selectedStep === s.step ? ' on' : ''),
      onclick: () => { ST.selectedStep = s.step; drawStations(); },
    },
      el('span', {class: 'ws-idx'}, String(s.step)),
      el('div', {class: 't'},
        el('b', {class: 'ell'}, s.title),
        el('small', {class: 'ell'}, s.artist + ' · ' + s.why),
      ),
      el('span', {class: 'tiny mute num'}, s.score.toFixed(2)),
    )),
  ];

  const detailCard = buildStepDetail(tr);

  fill('stBody',
    rejectBar,
    canvasCard,
    el('div', {class: 'grid g2', style: 'margin-top:16px;align-items:start'},
      el('div', {class: 'card'},
        el('div', {class: 'head'}, el('h2', {}, 'Walk sequence'), el('div', {class: 'right'}, el('span', {class: 'sub'}, nTracks(paths.length)))),
        el('div', {class: 'walk-list'}, stepRows),
      ),
      detailCard,
    ),
  );

  requestAnimationFrame(() => paintWalkCanvas(canvas, tip, tr));
}

function buildStepDetail(tr) {
  if (ST.selectedStep === 0) {
    const s = tr.seed;
    return el('div', {class: 'card'},
      el('div', {class: 'head'}, el('h2', {}, 'Seed track'), el('div', {class: 'right'}, badge('Start', 'acc'))),
      el('div', {class: 'strong'}, s.title),
      el('div', {class: 'small mute'}, [s.artist, s.album].filter(Boolean).join(' · ')),
      el('dl', {class: 'kv', style: 'margin-top:12px'},
        el('dt', {}, 'Genres'), el('dd', {}, (s.genres || []).join(', ') || '—'),
        el('dt', {}, 'BPM'), el('dd', {class: 'num'}, s.bpm ? String(s.bpm) : '—'),
        el('dt', {}, 'Energy'), el('dd', {class: 'num'}, s.energy != null ? String(s.energy) : '—'),
        el('dt', {}, 'Mode'), el('dd', {}, tr.focused ? 'Focused (seed genre umbrella)' : 'Open drift'),
      ),
    );
  }
  const step = (tr.steps || []).find(x => x.step === ST.selectedStep);
  if (!step) return el('div', {class: 'card'}, empty('info', 'Select a step', ''));

  const cands = step.candidates || [];
  return el('div', {class: 'card'},
    el('div', {class: 'head'},
      el('div', {}, el('h2', {}, 'Step ' + step.step + ' · Why chosen'), el('div', {class: 'sub'}, step.why)),
      el('div', {class: 'right'},
        btn('Steer away', () => { ST.rejected.push(step.path); runWalk(); }, 'ghost danger', 'x'),
      ),
    ),
    el('div', {class: 'strong'}, step.title),
    el('div', {class: 'small mute'}, [step.artist, step.album].filter(Boolean).join(' · ')),
    el('div', {class: 'chips'},
      el('span', {class: 'chip num'}, 'Total ' + step.score.toFixed(3)),
      el('span', {class: 'chip num'}, 'Affinity ' + step.affinity.toFixed(3)),
      el('span', {class: 'chip num'}, 'Segue ' + step.segue.toFixed(3)),
      step.flavour ? el('span', {class: 'chip'}, 'Flavour: ' + step.flavour) : null,
      step.bpm ? el('span', {class: 'chip num'}, step.bpm + ' BPM') : null,
    ),
    el('div', {class: 'section-title', style: 'margin-top:16px'}, 'Top candidates considered'),
    cands.length ? el('table', {class: 'tracks'},
      el('thead', {}, el('tr', {},
        el('th', {}, 'Track / Artist'),
        el('th', {}, 'Reason'),
        el('th', {style: 'text-align:right'}, 'Aff'),
        el('th', {style: 'text-align:right'}, 'Seg'),
        el('th', {style: 'text-align:right'}, 'Score'),
      )),
      el('tbody', {}, cands.map(c => el('tr', {class: c.chosen ? 'sel' : ''},
        el('td', {}, el('b', {class: 'ell', style: 'max-width:180px'}, c.title), el('small', {class: 'ell', style: 'max-width:180px'}, c.artist)),
        el('td', {class: 'tiny mute'}, c.why),
        el('td', {class: 'num', style: 'text-align:right'}, c.affinity.toFixed(2)),
        el('td', {class: 'num', style: 'text-align:right'}, c.segue.toFixed(2)),
        el('td', {class: 'num strong', style: 'text-align:right'}, c.score.toFixed(2)),
      ))),
    ) : el('div', {class: 'small mute'}, 'No other candidates in range.'),
  );
}

function paintWalkCanvas(canvas, tip, tr) {
  if (!canvas || !canvas.isConnected) return;
  const g = tr.graph || {nodes: [], edges: []};
  const nodes = g.nodes || [];
  const edges = g.edges || [];
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const rect = canvas.getBoundingClientRect();
  const W = Math.max(320, rect.width || 720);
  const H = 340;
  canvas.width = Math.round(W * dpr);
  canvas.height = Math.round(H * dpr);
  canvas.style.height = H + 'px';

  const ctx = canvas.getContext('2d');
  if (!ctx) return;
  ctx.scale(dpr, dpr);

  const cs = getComputedStyle(document.documentElement);
  const cAccent = cs.getPropertyValue('--accent').trim() || '#ffd60a';
  const cBlue = cs.getPropertyValue('--blue').trim() || '#0a84ff';
  const cInk = cs.getPropertyValue('--ink').trim() || '#f5f5f7';
  const cMute = cs.getPropertyValue('--mute').trim() || '#9a9aa3';
  const cLine = cs.getPropertyValue('--line2').trim() || 'rgba(255,255,255,0.14)';
  const cCard = cs.getPropertyValue('--card').trim() || '#17171a';

  const padX = 48, padY = 36;
  const byId = new Map();
  const screenNodes = nodes.map(n => {
    const sx = padX + ((n.x + 1) / 2) * (W - padX * 2);
    const sy = padY + ((1 - (n.y + 1) / 2)) * (H - padY * 2);
    const sn = {...n, sx, sy, r: n.isSeed ? 11 : n.visited ? 8.5 : 5};
    byId.set(n.id, sn);
    return sn;
  });
  ST.screenNodes = screenNodes;

  const selectedUnit = ST.selectedStep === 0
    ? tr.seed.unit
    : ((tr.steps || []).find(s => s.step === ST.selectedStep) || {}).unit;

  const draw = () => {
    ctx.clearRect(0, 0, W, H);

    // 1. Background affinity & collab edges
    for (const e of edges) {
      if (e.kind === 'walk') continue;
      const a = byId.get(e.from), b = byId.get(e.to);
      if (!a || !b) continue;
      ctx.beginPath();
      ctx.moveTo(a.sx, a.sy);
      ctx.lineTo(b.sx, b.sy);
      ctx.strokeStyle = e.kind === 'collab' ? cBlue : cLine;
      ctx.globalAlpha = e.kind === 'collab' ? 0.5 : Math.min(0.45, Math.max(0.12, (e.weight || 0.4) * 0.45));
      ctx.lineWidth = e.kind === 'collab' ? 1.5 : 1;
      ctx.stroke();
    }
    ctx.globalAlpha = 1;

    // 2. Directed walk path edges
    for (const e of edges) {
      if (e.kind !== 'walk') continue;
      const a = byId.get(e.from), b = byId.get(e.to);
      if (!a || !b) continue;
      const active = e.step === ST.selectedStep;
      ctx.beginPath();
      ctx.moveTo(a.sx, a.sy);
      ctx.lineTo(b.sx, b.sy);
      ctx.strokeStyle = cAccent;
      ctx.globalAlpha = active ? 1 : 0.72;
      ctx.lineWidth = active ? 3.2 : 2;
      ctx.stroke();

      // Arrowhead near target
      const dx = b.sx - a.sx, dy = b.sy - a.sy;
      const dist = Math.hypot(dx, dy);
      if (dist > 22) {
        const ux = dx / dist, uy = dy / dist;
        const tx = b.sx - ux * (b.r + 4), ty = b.sy - uy * (b.r + 4);
        const sz = active ? 7 : 5.5;
        ctx.beginPath();
        ctx.moveTo(tx, ty);
        ctx.lineTo(tx - ux * sz - uy * sz * 0.55, ty - uy * sz + ux * sz * 0.55);
        ctx.lineTo(tx - ux * sz + uy * sz * 0.55, ty - uy * sz - ux * sz * 0.55);
        ctx.closePath();
        ctx.fillStyle = cAccent;
        ctx.fill();
      }
    }
    ctx.globalAlpha = 1;

    // 3. Nodes (unvisited first, then visited, then seed)
    const ordered = [...screenNodes].sort((a, b) => (a.isSeed ? 2 : a.visited ? 1 : 0) - (b.isSeed ? 2 : b.visited ? 1 : 0));
    for (const n of ordered) {
      const isSel = n.id === selectedUnit;
      const isHov = ST.hoverNode && ST.hoverNode.id === n.id;

      if (isSel || isHov) {
        ctx.beginPath();
        ctx.arc(n.sx, n.sy, n.r + 5, 0, Math.PI * 2);
        ctx.fillStyle = cAccent;
        ctx.globalAlpha = 0.25;
        ctx.fill();
        ctx.globalAlpha = 1;
      }

      ctx.beginPath();
      ctx.arc(n.sx, n.sy, n.r, 0, Math.PI * 2);
      ctx.fillStyle = n.isSeed ? cAccent : n.visited ? genreColor(n.genres) : cCard;
      ctx.fill();
      ctx.lineWidth = n.visited || n.isSeed ? 2 : 1.5;
      ctx.strokeStyle = isSel ? cInk : (n.visited || n.isSeed ? cAccent : genreColor(n.genres));
      ctx.stroke();

      // Step number inside visited node
      if (n.isSeed || n.visited) {
        ctx.fillStyle = n.isSeed ? '#111' : '#fff';
        ctx.font = '700 9.5px -apple-system, BlinkMacSystemFont, sans-serif';
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        ctx.fillText(n.isSeed ? 'S' : String(n.firstStep), n.sx, n.sy + 0.5);
      }

      // Label visited/seed/hovered nodes
      if (n.isSeed || n.visited || isHov) {
        ctx.fillStyle = isSel || isHov ? cInk : cMute;
        ctx.font = (isSel || n.isSeed ? '600 ' : '500 ') + '11px -apple-system, BlinkMacSystemFont, sans-serif';
        ctx.textAlign = 'center';
        ctx.textBaseline = 'top';
        const lbl = n.name.length > 20 ? n.name.slice(0, 19) + '…' : n.name;
        ctx.fillText(lbl, n.sx, n.sy + n.r + 4);
      }
    }
  };

  draw();

  const hitTest = e => {
    const r = canvas.getBoundingClientRect();
    const x = e.clientX - r.left, y = e.clientY - r.top;
    let best = null, bestD = 20;
    for (const n of screenNodes) {
      const d = Math.hypot(n.sx - x, n.sy - y);
      if (d < bestD) { bestD = d; best = n; }
    }
    return best;
  };

  canvas.onpointermove = e => {
    const hit = hitTest(e);
    ST.hoverNode = hit;
    canvas.style.cursor = hit ? 'pointer' : 'default';
    if (hit) {
      tip.hidden = false;
      tip.textContent = hit.name + (hit.genres && hit.genres.length ? ' · ' + hit.genres.slice(0, 3).join(', ') : '');
      tip.style.left = Math.min(W - 12, Math.max(12, hit.sx)) + 'px';
      tip.style.top = Math.max(12, hit.sy - hit.r - 8) + 'px';
    } else {
      tip.hidden = true;
    }
    draw();
  };

  canvas.onpointerleave = () => {
    ST.hoverNode = null;
    tip.hidden = true;
    draw();
  };

  canvas.onclick = e => {
    const hit = hitTest(e);
    if (!hit) return;
    if (hit.isSeed) {
      ST.selectedStep = 0;
      drawStations();
    } else if (hit.firstStep != null) {
      ST.selectedStep = hit.firstStep;
      drawStations();
    }
  };
}

export function initStations() {
  $('stSeedInput').addEventListener('input', e => {
    clearTimeout(findTimer);
    const q = e.target.value.trim();
    if (!q) { fill('stFound'); $('stFound').classList.remove('show'); return; }
    findTimer = setTimeout(async () => {
      const r = await get('/api/library/search?q=' + encodeURIComponent(q)).catch(() => null);
      if (!r || $('stSeedInput').value.trim() !== q) return;
      const rows = (r.tracks || []).slice(0, 25);
      fill('stFound', rows.length
        ? rows.map(t => el('div', {class: 'qf', style: 'cursor:pointer', onclick: () => seedStation(t)},
          el('div', {class: 't'}, el('b', {class: 'ell'}, t.t || t.p.split('/').pop()), el('small', {class: 'ell'}, [t.a, t.al].filter(Boolean).join(' · ')))))
        : [el('div', {class: 'small mute', style: 'padding:10px 12px'}, 'No tracks match in library mirror.')]);
      $('stFound').classList.add('show');
    }, 150);
  });
  $('stSeedInput').addEventListener('keydown', e => {
    if (e.key === 'Escape') { fill('stFound'); $('stFound').classList.remove('show'); }
  });
  document.addEventListener('pointerdown', e => {
    const f = $('stFound'), inp = $('stSeedInput');
    if (f && f.classList.contains('show') && !f.contains(e.target) && e.target !== inp) {
      f.classList.remove('show');
    }
  });
  $('stUseNow').addEventListener('click', () => {
    if (!app.NP || !app.NP.path) return;
    seedStation({p: app.NP.path, t: app.NP.title, a: app.NP.artist, al: app.NP.album});
  });
  $('stLen').addEventListener('change', e => { ST.length = Number(e.target.value) || 15; if (ST.seed) runWalk(); });
  $('stMaxArt').addEventListener('change', e => { ST.maxPerArtist = Number(e.target.value) || 2; if (ST.seed) runWalk(); });
  $('stFocused').addEventListener('change', e => { ST.focused = e.target.checked; if (ST.seed) runWalk(); });
  $('stRun').addEventListener('click', runWalk);
}
''';
