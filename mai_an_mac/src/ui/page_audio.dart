/// Audio & DSP page module (`/js/pages/audio.js`): 10-band EQ, Dynamism, and Punch (Phase B4).
const uiPageAudioJs = r'''
import {app} from '/js/state.js';
import {
  $, el, sv, fill, badge, btn, empty, notice, icon, notify, go,
} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';
import {confirmAction} from '/js/components.js';
import {soundFromPhone} from '/js/macplayer.js';

let dsp = null;
let loading = false;
let loadError = null;
let lastLive = false;
let eqType = 'system'; // 'system' | 'custom'
let eqDragTimer = null;
let punchDragTimer = null;
let eqDragging = false;
let punchDragging = false;

// Live meter subscription (`dsp.meter_sub`).
let meterSubId = null;
let meterUnsub = null;
let meterData = null;

function fmtFreq(hz) {
  if (hz >= 1000) {
    const k = hz / 1000;
    return (hz % 1000 === 0 ? k.toFixed(0) : k.toFixed(1)) + ' kHz';
  }
  return Math.round(hz) + ' Hz';
}

function fmtSignedDb(v) {
  const n = Number(v) || 0;
  const s = n.toFixed(1);
  return (n > 0 ? '+' : '') + s + ' dB';
}

function fmtMs(v) {
  return v >= 1000 ? (v / 1000).toFixed(2) + ' s' : v.toFixed(v < 10 ? 1 : 0) + ' ms';
}

function fmtDb(v) {
  return (v > 0 ? '+' : '') + v.toFixed(1) + ' dB';
}

function fmtAmount(v) {
  return (v >= 0 ? '+' : '') + v.toFixed(2) + '×';
}

function punchBandLabel(crossovers, b) {
  if (!crossovers || !crossovers.length) return 'Band ' + (b + 1);
  if (b === 0) return '< ' + fmtFreq(crossovers[0]);
  if (b === crossovers.length) return '> ' + fmtFreq(crossovers[crossovers.length - 1]);
  return fmtFreq(crossovers[b - 1]) + '–' + fmtFreq(crossovers[b]);
}

function eqCurveAt(centres, gains, hz) {
  const n = Math.min(centres.length, gains.length);
  if (!n) return 0;
  if (hz <= centres[0]) return gains[0];
  if (hz >= centres[n - 1]) return gains[n - 1];
  for (let i = 0; i < n - 1; i++) {
    if (hz <= centres[i + 1]) {
      const u = (Math.log(hz) - Math.log(centres[i])) / (Math.log(centres[i + 1]) - Math.log(centres[i]));
      const s = u * u * (3 - 2 * u);
      return gains[i] + (gains[i + 1] - gains[i]) * s;
    }
  }
  return gains[n - 1];
}

export function renderAudio(s) {
  const canDsp = rpcCan(s, 'dsp.state');
  if (canDsp && !lastLive) {
    dsp = null;
    loadError = null;
  }
  lastLive = canDsp;

  if (!canDsp) {
    stopMeter();
    $('audioHeadRight').replaceChildren();
    const why = app.live
      ? app.live.name + ' needs an update to control EQ, Dynamism, and Punch from this computer.'
      : 'Connect the phone (or turn on Stay reachable) to tune its EQ, Dynamism, and Punch live.';
    fill('audioBody', el('div', {class: 'card'}, empty('sliders', 'Audio & DSP is offline', why)));
    return;
  }

  if (!dsp && !loading && !loadError) {
    loadDsp();
    return;
  }

  // While actively dragging a slider or editing a form control inside Audio & DSP,
  // avoid tearing down the DOM on periodic state ticks.
  if (eqDragging || punchDragging) return;
  const ae = document.activeElement;
  if (ae && $('audioBody').contains(ae) && /INPUT|SELECT|TEXTAREA/.test(ae.tagName)) {
    syncMeterSubscription();
    return;
  }

  drawAudio();
  syncMeterSubscription();
}

export function leaveAudio() {
  stopMeter();
}

async function loadDsp(silent = false) {
  if (loading) return;
  loading = true;
  loadError = null;
  if (!silent && !dsp) {
    fill('audioBody', el('div', {class: 'card'}, empty('sliders', 'Loading Audio & DSP…', 'Reading EQ, Dynamism, and Punch from the phone.')));
  }
  try {
    dsp = await rpcCall('dsp.state', {}, {timeoutMs: 8000});
    soundFromPhone(dsp);
    eqType = dsp.eq && dsp.eq.presetType === 'custom' ? 'custom' : 'system';
  } catch (e) {
    // The phone left or changed how it connects mid-read: no error, it's
    // read again once it's back.
    if (e.code !== 'offline') loadError = e.message || 'Could not load DSP state from the phone';
  } finally {
    loading = false;
    if (document.body.dataset.page === 'audio') {
      drawAudio();
      syncMeterSubscription();
    }
  }
}

function syncMeterSubscription() {
  const onPage = document.body.dataset.page === 'audio';
  const want = onPage && dsp && dsp.punch && dsp.punch.enabled && rpcCan(app.S, 'dsp.meter_sub');
  if (want && !meterSubId) startMeter();
  else if (!want && meterSubId) stopMeter();
}

async function startMeter() {
  if (meterSubId || !app.events) return;
  try {
    const res = await rpcCall('dsp.meter_sub', {}, {timeoutMs: 6000});
    if (!res || !res.sub) return;
    if (document.body.dataset.page !== 'audio' || !dsp || !dsp.punch || !dsp.punch.enabled) {
      rpcCancel(res.sub).catch(() => {});
      return;
    }
    meterSubId = res.sub;
    meterUnsub = app.events.onRpcEvent(meterSubId, data => {
      meterData = data;
      updateMeterDom();
    });
  } catch (_) {}
}

function stopMeter() {
  const id = meterSubId;
  meterSubId = null;
  meterData = null;
  if (meterUnsub) { meterUnsub(); meterUnsub = null; }
  if (id) rpcCancel(id).catch(() => {});
}

function updateMeterDom() {
  const host = $('punchMeterBox');
  if (!host || !meterData || !dsp || !dsp.punch) return;
  const maxDb = Math.max(dsp.punch.max_boost_db || 8, 1);
  const bands = meterData.bands || [];
  const bars = host.querySelectorAll('.pm-bar');
  bars.forEach((bar, i) => {
    const db = Number(bands[i]) || 0;
    const pct = Math.min(1, Math.abs(db) / maxDb) * 50;
    const fillEl = bar.querySelector('i');
    if (!fillEl) return;
    fillEl.className = db >= 0 ? 'pos' : 'neg';
    fillEl.style.height = pct + '%';
    fillEl.style.top = db >= 0 ? (50 - pct) + '%' : '50%';
  });
  const statusEl = $('punchMeterStatus');
  if (statusEl) {
    const lim = Number(meterData.limiterDb) || 0;
    statusEl.textContent = !meterData.active
      ? 'Idle: start playback on the phone to see Punch react.'
      : 'Limiter ' + (lim < -0.05 ? lim.toFixed(1) + ' dB' : 'idle');
  }
  const boostEl = $('dynBoostVal');
  if (boostEl && typeof meterData.activeBoostDb === 'number') {
    const b = meterData.activeBoostDb;
    boostEl.textContent = b > 0 ? '+' + b.toFixed(1) + ' dB' : '0.0 dB';
  }
}

async function sendDspSet(payload, {silent = false, redraw = true} = {}) {
  try {
    const next = await rpcCall('dsp.set', payload, {timeoutMs: 8000});
    dsp = next;
    soundFromPhone(dsp);
    if (next.eq && payload.persist !== false) {
      eqType = next.eq.presetType === 'custom' ? 'custom' : 'system';
    }
    if (redraw && !eqDragging && !punchDragging) {
      drawAudio();
      syncMeterSubscription();
    }
    return true;
  } catch (e) {
    if (!silent) notify(e.message || 'DSP update failed', {kind: 'problem'});
    return false;
  }
}

async function sendPreset(params, successMsg) {
  try {
    const next = await rpcCall('dsp.preset', params, {timeoutMs: 8000});
    dsp = next;
    soundFromPhone(dsp);
    if (next.eq) eqType = next.eq.presetType === 'custom' ? 'custom' : 'system';
    if (successMsg) notify(successMsg);
    drawAudio();
    syncMeterSubscription();
    return true;
  } catch (e) {
    notify(e.message || 'Preset change failed', {kind: 'problem'});
    return false;
  }
}

function scheduleEqLive(gains) {
  clearTimeout(eqDragTimer);
  eqDragTimer = setTimeout(() => {
    sendDspSet({eq: {gains: [...gains]}, persist: false}, {silent: true, redraw: false});
  }, 75);
}

function commitEqGains(gains) {
  clearTimeout(eqDragTimer);
  eqDragging = false;
  sendDspSet({eq: {gains: [...gains]}, persist: true});
}

function schedulePunchLive(patch) {
  clearTimeout(punchDragTimer);
  punchDragTimer = setTimeout(() => {
    sendDspSet({punch: patch, persist: false}, {silent: true, redraw: false});
  }, 75);
}

function commitPunch(patch) {
  clearTimeout(punchDragTimer);
  punchDragging = false;
  sendDspSet({punch: patch, persist: true});
}

function drawAudio() {
  if (loadError) {
    fill('audioHeadRight');
    fill('audioBody', el('div', {class: 'card'}, empty('alert', 'Could not load Audio & DSP', loadError),
      el('div', {class: 'btns', style: 'justify-content:center;margin-top:10px'}, btn('Try again', () => loadDsp(), 'primary', 'refresh'))));
    return;
  }
  if (!dsp) return;

  const eq = dsp.eq;
  const dyn = dsp.dynamism;
  const punch = dsp.punch;

  const activeBadges = [];
  if (eq.enabled) activeBadges.push(badge('EQ: ' + eq.activePreset, 'acc'));
  if (dyn.enabled) activeBadges.push(badge('Dynamism' + (dyn.activeBoostDb > 0 ? ' +' + dyn.activeBoostDb.toFixed(1) + ' dB' : ''), 'ok'));
  if (punch.enabled) activeBadges.push(badge('Punch: ' + punch.preset, 'blue'));
  fill('audioHeadRight', ...activeBadges, btn('Refresh', () => loadDsp(), 'ghost', 'refresh'));

  fill('audioBody',
    buildEqCard(eq),
    el('div', {class: 'grid g2', style: 'margin-top:16px'},
      buildDynamismCard(dyn),
      buildPunchSummaryCard(punch),
    ),
    punch.enabled ? buildPunchControls(punch) : null,
  );
}

function buildEqCurveSvg(centres, gains, minDb, maxDb, enabled, onBandChange, onBandEnd) {
  const W = 640, H = 160, padX = 28, padY = 18;
  const plotW = W - padX * 2, plotH = H - padY * 2;
  const minLog = Math.log(centres[0]), maxLog = Math.log(centres[centres.length - 1]);
  const xForHz = hz => padX + ((Math.log(hz) - minLog) / (maxLog - minLog)) * plotW;
  const yForDb = db => padY + ((maxDb - db) / (maxDb - minDb)) * plotH;
  const dbForY = y => {
    const raw = maxDb - ((y - padY) / plotH) * (maxDb - minDb);
    return Math.max(minDb, Math.min(maxDb, Math.round(raw * 10) / 10));
  };

  const svg = sv('svg', {class: 'eq-svg' + (enabled ? '' : ' off'), viewBox: '0 0 ' + W + ' ' + H, role: 'img', 'aria-label': '10-band equalizer curve'});

  // Horizontal grid lines (+12, +6, 0, -6, -12)
  for (const db of [12, 6, 0, -6, -12]) {
    const y = yForDb(db);
    svg.append(sv('line', {x1: padX, x2: W - padX, y1: y, y2: y, class: db === 0 ? 'zero' : 'grid'}));
    const lbl = sv('text', {x: padX - 6, y: y + 3, 'text-anchor': 'end', class: 'ax'});
    lbl.textContent = db === 0 ? '0' : (db > 0 ? '+' + db : String(db));
    svg.append(lbl);
  }

  const areaPath = sv('path', {class: 'eq-area'});
  const linePath = sv('path', {class: 'eq-line'});
  svg.append(areaPath, linePath);

  const dots = [];
  const updateCurve = () => {
    const pts = [];
    const steps = 120;
    for (let s = 0; s <= steps; s++) {
      const hz = Math.exp(minLog + (s / steps) * (maxLog - minLog));
      const g = eqCurveAt(centres, gains, hz);
      pts.push([xForHz(hz), yForDb(g)]);
    }
    const dLine = pts.map(([x, y], idx) => (idx ? 'L' : 'M') + x.toFixed(1) + ',' + y.toFixed(1)).join(' ');
    const zeroY = yForDb(0).toFixed(1);
    const dArea = dLine + ' L' + pts[pts.length - 1][0].toFixed(1) + ',' + zeroY + ' L' + pts[0][0].toFixed(1) + ',' + zeroY + ' Z';
    linePath.setAttribute('d', dLine);
    areaPath.setAttribute('d', dArea);
    dots.forEach((dot, i) => {
      dot.setAttribute('cx', xForHz(centres[i]).toFixed(1));
      dot.setAttribute('cy', yForDb(gains[i]).toFixed(1));
    });
  };

  centres.forEach((hz, i) => {
    const cx = xForHz(hz);
    const cy = yForDb(gains[i]);
    const c = sv('circle', {cx: cx.toFixed(1), cy: cy.toFixed(1), r: '6', class: 'eq-dot', 'data-band': String(i)});
    if (enabled) {
      c.addEventListener('pointerdown', e => {
        e.preventDefault();
        c.setPointerCapture(e.pointerId);
        eqDragging = true;
        const move = ev => {
          const rect = svg.getBoundingClientRect();
          const svgY = ((ev.clientY - rect.top) / rect.height) * H;
          const db = dbForY(svgY);
          gains[i] = db;
          updateCurve();
          onBandChange(i, db);
        };
        const up = ev => {
          c.removeEventListener('pointermove', move);
          c.removeEventListener('pointerup', up);
          c.removeEventListener('pointercancel', up);
          onBandEnd();
        };
        c.addEventListener('pointermove', move);
        c.addEventListener('pointerup', up);
        c.addEventListener('pointercancel', up);
      });
    }
    dots.push(c);
    svg.append(c);
  });

  updateCurve();
  return {svg, updateCurve};
}

function buildEqCard(eq) {
  const gains = [...eq.gains];
  const centres = eq.centresHz || [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
  const minDb = eq.minDb ?? -12;
  const maxDb = eq.maxDb ?? 12;
  const enabled = !!eq.enabled;
  const hasNonZero = gains.some(g => Math.abs(g) >= 0.05);
  const customMap = eq.customPresets || {};
  const customNames = Object.keys(customMap).filter(n => n !== 'Custom').sort();
  const options = eqType === 'system'
    ? (eq.systemPresetOrder || ['Flat', 'Rock', 'Pop', 'Jazz', 'Classical', 'Electronic', 'Bass Booster', 'Vocal Booster'])
    : ['Custom', ...customNames];

  const sliderInputs = [];
  const valLabels = [];

  const curve = buildEqCurveSvg(
    centres, gains, minDb, maxDb, enabled,
    (i, db) => {
      if (sliderInputs[i]) sliderInputs[i].value = String(db);
      if (valLabels[i]) valLabels[i].textContent = fmtSignedDb(db);
      scheduleEqLive(gains);
    },
    () => commitEqGains(gains),
  );

  const presetSelect = el('select', {
    class: 'dsp-select',
    'aria-label': 'Equalizer preset',
    onchange: e => sendPreset({target: 'eq', action: 'apply', name: e.target.value}),
  }, options.map(n => el('option', {value: n, selected: n === eq.activePreset ? true : null}, n)));
  if (!options.includes(eq.activePreset)) {
    presetSelect.value = options[0];
  }

  const typeSeg = el('div', {class: 'seg'},
    el('button', {
      class: eqType === 'system' ? 'on' : '',
      onclick: () => {
        if (eqType === 'system') return;
        eqType = 'system';
        const sys = eq.systemPresetOrder || ['Flat'];
        const target = sys.includes(eq.activePreset) ? eq.activePreset : 'Flat';
        sendPreset({target: 'eq', action: 'apply', name: target});
      },
    }, 'System Presets'),
    el('button', {
      class: eqType === 'custom' ? 'on' : '',
      onclick: () => {
        if (eqType === 'custom') return;
        eqType = 'custom';
        const target = eq.activePreset === 'Custom' || customNames.includes(eq.activePreset) ? eq.activePreset : 'Custom';
        sendPreset({target: 'eq', action: 'apply', name: target});
      },
    }, 'Custom Presets'),
  );

  const bandsGrid = el('div', {class: 'eq-bands' + (enabled ? '' : ' off')},
    centres.map((hz, i) => {
      const valLbl = el('span', {class: 'eq-val num'}, fmtSignedDb(gains[i]));
      const range = el('input', {
        type: 'range',
        min: String(minDb),
        max: String(maxDb),
        step: '0.5',
        value: String(gains[i]),
        disabled: !enabled,
        'aria-label': fmtFreq(hz) + ' gain',
        oninput: e => {
          eqDragging = true;
          const v = Math.round(Number(e.target.value) * 10) / 10;
          gains[i] = v;
          valLbl.textContent = fmtSignedDb(v);
          curve.updateCurve();
          scheduleEqLive(gains);
        },
        onchange: () => commitEqGains(gains),
      });
      sliderInputs[i] = range;
      valLabels[i] = valLbl;
      return el('div', {class: 'eq-band'},
        el('span', {class: 'eq-freq num'}, fmtFreq(hz)),
        range,
        valLbl,
      );
    }),
  );

  const saveInput = el('input', {
    type: 'text',
    placeholder: 'Save current curve as custom preset…',
    maxlength: '80',
    style: 'max-width:280px',
  });
  const doSave = async () => {
    const name = saveInput.value.trim();
    if (!name) { notify('Preset name cannot be empty.', {kind: 'problem'}); return; }
    const ok = await sendPreset({target: 'eq', action: 'save', name, gains}, "Preset '" + name + "' saved.");
    if (ok) saveInput.value = '';
  };
  saveInput.addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); doSave(); } });

  const customList = customNames.length ? el('div', {class: 'list', style: 'margin-top:12px'},
    customNames.map(name => el('div', {class: 'item'},
      el('div', {class: 'thumb ' + (name === eq.activePreset ? 'ok' : '')}, icon('sliders')),
      el('div', {class: 't'},
        el('b', {}, name),
        el('small', {class: 'mono'}, '[' + (customMap[name] || []).map(v => (v >= 0 ? '+' : '') + Number(v).toFixed(1)).join(', ') + '] dB'),
      ),
      el('div', {class: 'end'},
        name === eq.activePreset
          ? badge('Active', 'acc')
          : btn('Apply', () => sendPreset({target: 'eq', action: 'apply', name}, "Applied '" + name + "'."), 'ghost'),
        btn('Delete', async () => {
          const ok = await confirmAction('dsp.delete_preset', {
            vars: {name},
            fallback: {
              title: "Delete '" + name + "'?",
              message: 'This custom EQ preset will be removed.',
              confirm: 'Delete',
              cancel: 'Cancel',
              danger: true,
            },
          });
          if (ok) sendPreset({target: 'eq', action: 'delete', name}, "Deleted preset '" + name + "'.");
        }, 'ghost danger', 'trash'),
      ),
    )),
  ) : null;

  return el('div', {class: 'card'},
    el('div', {class: 'head'},
      el('div', {class: 'ico acc'}, icon('sliders')),
      el('div', {}, el('h2', {}, '10-Band Equalizer'), el('div', {class: 'sub'}, 'Shape frequency bands live on the phone.')),
      el('div', {class: 'right'},
        enabled && hasNonZero ? btn('Reset Flat', () => sendPreset({target: 'eq', action: 'apply', name: 'Flat'}, 'EQ reset to Flat'), 'ghost', 'undo') : null,
        el('label', {class: 'switch', title: 'Enable 10-Band Equalizer'},
          el('input', {type: 'checkbox', checked: enabled ? true : null, onchange: e => sendDspSet({eq: {enabled: e.target.checked}, persist: true})}),
          el('span', {}),
        ),
      ),
    ),
    el('div', {class: 'row between', style: 'flex-wrap:wrap;margin-bottom:12px'},
      typeSeg,
      el('div', {class: 'row', style: 'gap:8px'},
        el('span', {class: 'small mute'}, 'Preset'),
        presetSelect,
      ),
    ),
    el('div', {class: 'eq-curve-wrap'}, curve.svg),
    bandsGrid,
    el('div', {class: 'row', style: 'margin-top:14px;padding-top:14px;border-top:1px solid var(--line);flex-wrap:wrap'},
      saveInput,
      btn('Save Preset', doSave, '', 'plus'),
    ),
    customList,
  );
}

function buildDynamismCard(dyn) {
  const boost = Number(dyn.activeBoostDb) || 0;
  return el('div', {class: 'card'},
    el('div', {class: 'head'},
      el('div', {class: 'ico warn'}, icon('bolt')),
      el('div', {}, el('h2', {}, 'Dynamic Punchiness'), el('div', {class: 'sub'}, 'Automatically boosts gain from track energy and beat strength.')),
    ),
    !dyn.available && dyn.note ? notice('warn', 'alert', dyn.note,
      btn('Open Library upkeep', () => {
        go('devices/health');
        setTimeout(() => { const c = $('upkeepCard'); if (c) c.scrollIntoView({behavior: 'smooth', block: 'start'}); }, 60);
      }, 'ghost', 'arrow')) : null,
    el('label', {class: 'opt', style: 'cursor:pointer'},
      el('div', {},
        el('div', {class: 't'}, 'Enable Dynamism Enhancement'),
        el('div', {class: 'x'}, 'Uses per-track acoustic features to scale loudness and contour.'),
      ),
      el('span', {class: 'switch'},
        el('input', {
          type: 'checkbox',
          checked: dyn.enabled ? true : null,
          disabled: !dyn.available && !dyn.enabled,
          onchange: e => sendDspSet({dynamism: {enabled: e.target.checked}, persist: true}),
        }),
        el('span', {}),
      ),
    ),
    el('div', {class: 'opt'},
      el('div', {},
        el('div', {class: 't'}, 'Active Track Boost'),
        el('div', {class: 'x'}, boost > 0 ? 'Acoustic energy enhancement active on current track.' : 'No track boost active right now.'),
      ),
      el('span', {class: 'badge ' + (boost > 0 ? 'warn' : ''), id: 'dynBoostVal'}, boost > 0 ? '+' + boost.toFixed(1) + ' dB' : '0.0 dB'),
    ),
    el('label', {class: 'opt', style: 'cursor:pointer'},
      el('div', {},
        el('div', {class: 't'}, 'Auto-analyse new tracks'),
        el('div', {class: 'x'}, 'Computes DSP features after scans and downloads.'),
      ),
      el('span', {class: 'switch'},
        el('input', {
          type: 'checkbox',
          checked: dyn.autoAnalyse ? true : null,
          onchange: e => sendDspSet({dynamism: {auto_analyse: e.target.checked}, persist: true}),
        }),
        el('span', {}),
      ),
    ),
  );
}

function buildPunchSummaryCard(punch) {
  const on = !!punch.enabled;
  const presets = [...(punch.presets || ['Subtle', 'Punchy', 'Heavy', 'Drop', 'Tame']), 'Custom'];
  const resetTarget = (punch.presets || []).includes(punch.preset) ? punch.preset : 'Punchy';

  const presetSel = el('select', {
    class: 'dsp-select',
    'aria-label': 'Punch preset',
    onchange: e => {
      if (e.target.value !== 'Custom') {
        sendPreset({target: 'punch', action: 'apply', name: e.target.value}, 'Punch preset: ' + e.target.value);
      }
    },
  }, presets.map(p => el('option', {value: p, selected: p === punch.preset ? true : null}, p)));

  let meterBox = null;
  if (on) {
    const numBands = (punch.crossovers_hz || []).length + 1;
    meterBox = el('div', {class: 'pm-wrap', id: 'punchMeterBox'},
      el('div', {class: 'pm-bars'},
        Array.from({length: numBands}, (_, b) => el('div', {class: 'pm-col'},
          el('div', {class: 'pm-bar'}, el('span', {class: 'pm-mid'}), el('i', {})),
          el('span', {class: 'tiny mute'}, punchBandLabel(punch.crossovers_hz, b)),
        )),
      ),
      el('div', {class: 'tiny mute', id: 'punchMeterStatus', style: 'margin-top:8px'}, 'Listening for live meter…'),
    );
  }

  return el('div', {class: 'card'},
    el('div', {class: 'head'},
      el('div', {class: 'ico blue'}, icon('wave')),
      el('div', {}, el('h2', {}, 'Punch · Experimental'), el('div', {class: 'sub'}, 'Band-split transient expander with output limiter.')),
      el('div', {class: 'right'},
        el('label', {class: 'switch', title: 'Enable Punch'},
          el('input', {type: 'checkbox', checked: on ? true : null, onchange: e => sendDspSet({punch: {enabled: e.target.checked}, persist: true})}),
          el('span', {}),
        ),
      ),
    ),
    el('div', {class: 'opt', style: 'border-top:0;padding-top:0'},
      el('div', {}, el('div', {class: 't'}, 'Preset'), el('div', {class: 'x'}, 'Starting curve to tune from.')),
      el('div', {class: 'row', style: 'gap:8px'},
        presetSel,
        on ? btn('Reset', () => sendPreset({target: 'punch', action: 'apply', name: resetTarget}, 'Reset Punch to ' + resetTarget), 'ghost', 'undo') : null,
      ),
    ),
    meterBox,
  );
}

function punchSliderRow(label, value, key, ranges, {lo = null, hi = null, step = null, log = false, format, onLive, onCommit}) {
  const [rMin, rMax] = ranges[key] || [0, 1];
  const min = Math.max(rMin, lo != null ? lo : rMin);
  const max = Math.min(rMax, hi != null ? hi : rMax);
  const room = max > min;

  const toPos = v => log
    ? (Math.log(v) - Math.log(min)) / (Math.log(max) - Math.log(min))
    : (v - min) / (max - min);
  const fromPos = p => {
    let v = log
      ? Math.exp(Math.log(min) + p * (Math.log(max) - Math.log(min)))
      : min + p * (max - min);
    if (step != null) v = Math.round(v / step) * step;
    if (log) v = Number(v.toPrecision(3));
    return Math.max(min, Math.min(max, v));
  };

  const clamped = Math.max(min, Math.min(max, value));
  const valEl = el('span', {class: 'dsp-val num'}, format(clamped));
  const input = el('input', {
    type: 'range',
    min: '0',
    max: '1000',
    step: '1',
    value: String(room ? Math.round(Math.max(0, Math.min(1, toPos(clamped))) * 1000) : 0),
    disabled: !room,
    'aria-label': label,
    oninput: e => {
      punchDragging = true;
      const v = fromPos(Number(e.target.value) / 1000);
      valEl.textContent = format(v);
      onLive(v);
    },
    onchange: e => {
      const v = fromPos(Number(e.target.value) / 1000);
      valEl.textContent = format(v);
      onCommit(v);
    },
  });

  return el('div', {class: 'dsp-row'},
    el('span', {class: 'dsp-lbl'}, label),
    input,
    valEl,
  );
}

function buildPunchControls(punch) {
  const ranges = punch.ranges || {};
  const gap = punch.crossoverGap || 1.25;
  const amounts = [...(punch.amounts || [0.6, 0.3, 0.1, 0.0])];
  const crossovers = [...(punch.crossovers_hz || [120, 500, 3000])];

  const amountsCard = el('div', {class: 'card'},
    el('div', {class: 'head'}, el('h2', {}, 'Punch · Band Amounts'), el('div', {class: 'sub'}, 'dB extra gain per dB rise above average.')),
    amounts.map((v, b) => punchSliderRow(
      punchBandLabel(crossovers, b), v, 'amounts', ranges,
      {
        step: 0.05,
        format: fmtAmount,
        onLive: nv => { amounts[b] = nv; schedulePunchLive({amounts: [...amounts]}); },
        onCommit: nv => { amounts[b] = nv; commitPunch({amounts: [...amounts]}); },
      },
    )),
  );

  const timingCard = el('div', {class: 'card'},
    el('div', {class: 'head'}, el('h2', {}, 'Punch · Timing')),
    punchSliderRow('Attack', punch.attack_ms, 'attack_ms', ranges, {
      log: true, format: fmtMs,
      onLive: v => schedulePunchLive({attack_ms: v}),
      onCommit: v => commitPunch({attack_ms: v}),
    }),
    punchSliderRow('Release', punch.release_ms, 'release_ms', ranges, {
      log: true, format: fmtMs,
      onLive: v => schedulePunchLive({release_ms: v}),
      onCommit: v => commitPunch({release_ms: v}),
    }),
    punchSliderRow('Memory', punch.memory_ms, 'memory_ms', ranges, {
      log: true, format: fmtMs,
      onLive: v => schedulePunchLive({memory_ms: v}),
      onCommit: v => commitPunch({memory_ms: v}),
    }),
    punchSliderRow('Smoothing', punch.smooth_ms, 'smooth_ms', ranges, {
      log: true, format: fmtMs,
      onLive: v => schedulePunchLive({smooth_ms: v}),
      onCommit: v => commitPunch({smooth_ms: v}),
    }),
  );

  const rangeCard = el('div', {class: 'card'},
    el('div', {class: 'head'}, el('h2', {}, 'Punch · Range & Output')),
    punchSliderRow('Max boost', punch.max_boost_db, 'max_boost_db', ranges, {
      step: 0.5, format: fmtDb,
      onLive: v => schedulePunchLive({max_boost_db: v}),
      onCommit: v => commitPunch({max_boost_db: v}),
    }),
    punchSliderRow('Floor', punch.floor_db, 'floor_db', ranges, {
      step: 1, format: fmtDb,
      onLive: v => schedulePunchLive({floor_db: v}),
      onCommit: v => commitPunch({floor_db: v}),
    }),
    punchSliderRow('Output', punch.output_db, 'output_db', ranges, {
      step: 0.5, format: fmtDb,
      onLive: v => schedulePunchLive({output_db: v}),
      onCommit: v => commitPunch({output_db: v}),
    }),
    punchSliderRow('Ceiling', punch.ceiling_db, 'ceiling_db', ranges, {
      step: 0.1, format: fmtDb,
      onLive: v => schedulePunchLive({ceiling_db: v}),
      onCommit: v => commitPunch({ceiling_db: v}),
    }),
    punchSliderRow('Limiter release', punch.limiter_release_ms, 'limiter_release_ms', ranges, {
      log: true, format: fmtMs,
      onLive: v => schedulePunchLive({limiter_release_ms: v}),
      onCommit: v => commitPunch({limiter_release_ms: v}),
    }),
  );

  const crossCard = el('div', {class: 'card'},
    el('div', {class: 'head'}, el('h2', {}, 'Punch · Crossovers'), el('div', {class: 'sub'}, 'Where the bands split. Each stays between its neighbours.')),
    crossovers.map((hz, k) => punchSliderRow(
      'Split ' + (k + 1), hz, 'crossovers_hz', ranges,
      {
        lo: k === 0 ? null : crossovers[k - 1] * gap,
        hi: k === crossovers.length - 1 ? null : crossovers[k + 1] / gap,
        log: true,
        format: fmtFreq,
        onLive: nv => { crossovers[k] = nv; schedulePunchLive({crossovers_hz: [...crossovers]}); },
        onCommit: nv => { crossovers[k] = nv; commitPunch({crossovers_hz: [...crossovers]}); },
      },
    )),
  );

  return el('div', {class: 'grid g2', style: 'margin-top:16px'},
    amountsCard,
    timingCard,
    rangeCard,
    crossCard,
  );
}

export function initAudio() {
  // No static listeners needed; page renders dynamically when selected.
}
''';
