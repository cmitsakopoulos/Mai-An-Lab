/// The pill every selector (`.seg`) moves on (5.3), as on the phone: it
/// slides to the choice clicked, or is dragged along and taken where it is
/// let go. The choices stay plain buttons with `on`; this only watches them,
/// so no page has to do anything for it.
const String uiSlideJs = r'''
const live = new WeakSet(), moved = new WeakMap();
// Selectors just taken off the page: one drawn anew in the place of an old
// one takes its pill over, and slides from there.
const gone = new Map();
const KEYS = ['--px', '--py', '--pw', '--ph'];
const keyOf = s => s.id || s.getAttribute('aria-label') || '';
const choices = s => [...s.querySelectorAll(':scope>button')].filter(b => b.offsetWidth);
const boxOf = b => [b.offsetLeft, b.offsetTop, b.offsetWidth, b.offsetHeight];
const put = (s, box) => KEYS.forEach((k, i) => s.style.setProperty(k, box[i] + 'px'));

let drag = null;

function still(s, run) {
  s.classList.add('still'); run(); void s.offsetWidth; s.classList.remove('still');
}

function settle(s) {
  if (drag && drag.on && drag.seg === s) return;
  const b = choices(s).find(b => b.classList.contains('on'));
  if (!b) { s.classList.remove('slid'); return; }
  const was = s.classList.contains('slid');
  if (!was) {
    const old = gone.get(keyOf(s));
    still(s, () => { put(s, old && performance.now() - old.at < 400 ? old.box : boxOf(b)); s.classList.add('slid'); });
  }
  const to = boxOf(b);
  if (was && KEYS.some((k, i) => s.style.getPropertyValue(k) !== to[i] + 'px')) moved.set(s, performance.now());
  put(s, to);
}

const sizes = new ResizeObserver(all => {
  // Its room changed, not the choice: no slide, unless one is under way.
  for (const {target: s} of all) {
    if (!s.isConnected || drag && drag.seg === s) continue;
    if (performance.now() - (moved.get(s) || -1e9) < 300) settle(s); else still(s, () => settle(s));
  }
});

let due = false;
function look() {
  due = false;
  for (const s of document.getElementsByClassName('seg')) {
    if (!live.has(s)) { live.add(s); settle(s); sizes.observe(s); } else settle(s);
  }
}

function watch(list) {
  let any = false;
  for (const m of list) {
    const t = m.target;
    if (m.type === 'attributes') {
      if (t.parentElement?.classList.contains('seg')) any = true;
      continue;
    }
    if (t.closest?.('.seg')) any = true;
    for (const n of m.removedNodes) if (n.nodeType === 1) {
      for (const s of n.classList.contains('seg') ? [n] : n.getElementsByClassName('seg')) {
        if (s.classList.contains('slid') && keyOf(s)) gone.set(keyOf(s), {at: performance.now(), box: KEYS.map(k => parseFloat(s.style.getPropertyValue(k)))});
      }
    }
    if (!any) for (const n of m.addedNodes) if (n.nodeType === 1 && (n.classList.contains('seg') || n.getElementsByClassName('seg')[0])) any = true;
  }
  if (any && !due) { due = true; requestAnimationFrame(look); }
}

/// The pill with its middle at [x], as wide as what it lies on.
function under(boxes, x) {
  const mid = b => b[0] + b[2] / 2;
  if (x <= mid(boxes[0])) return boxes[0];
  for (let i = 1; i < boxes.length; i++) {
    const a = boxes[i - 1], b = boxes[i];
    if (x > mid(b)) continue;
    const t = (x - mid(a)) / (mid(b) - mid(a));
    return a.map((v, k) => v + (b[k] - v) * t);
  }
  return boxes[boxes.length - 1];
}

function follow(e) {
  const s = drag.seg, r = s.getBoundingClientRect(), bs = choices(s), boxes = bs.map(boxOf);
  const x = Math.min(Math.max(e.clientX - r.left, 0), r.width), y = Math.min(Math.max(e.clientY - r.top, 0), r.height);
  const line = boxes.every(b => b[1] === boxes[0][1]);
  const far = b => Math.max(b[0] - x, 0, x - b[0] - b[2]) + (line ? 0 : Math.max(b[1] - y, 0, y - b[1] - b[3]) * 9);
  const i = boxes.reduce((best, b, n) => far(b) < far(boxes[best]) ? n : best, 0);
  put(s, line ? under(boxes, x) : boxes[i]);
  if (drag.lit !== bs[i]) {
    drag.lit?.classList.remove('lit');
    (drag.lit = bs[i]).classList.add('lit');
  }
}

function end(take) {
  const d = drag; drag = null;
  if (!d || !d.on) return;
  d.seg.classList.remove('held');
  d.lit?.classList.remove('lit');
  if (take) {
    // The mouse coming up is a click of its own, on whatever lies there.
    const quiet = e => { if (e.isTrusted) { e.stopPropagation(); e.preventDefault(); } };
    addEventListener('click', quiet, true);
    setTimeout(() => removeEventListener('click', quiet, true));
    if (d.lit && !d.lit.disabled && !d.lit.classList.contains('on')) {
      put(d.seg, boxOf(d.lit));
      d.lit.click();
      // A page that saves first answers a little later; one that refuses
      // gets its old choice back.
      setTimeout(() => d.seg.isConnected && settle(d.seg), 800);
      return;
    }
  }
  settle(d.seg);
}

export function initSlide() {
  new MutationObserver(watch).observe(document.body, {subtree: true, childList: true, attributes: true, attributeFilter: ['class', 'hidden']});
  look();
  addEventListener('pointerdown', e => {
    const s = e.button === 0 && e.isPrimary && e.target.closest?.('.seg');
    if (s && choices(s).length > 1) drag = {seg: s, x: e.clientX, on: false, lit: null};
  });
  addEventListener('pointermove', e => {
    if (!drag || !e.isPrimary) return;
    if (!drag.seg.isConnected || !(e.buttons & 1)) return end(false);
    if (!drag.on) {
      if (Math.abs(e.clientX - drag.x) < 6) return;
      drag.on = true;
      drag.seg.classList.add('held');
    }
    follow(e);
  });
  addEventListener('pointerup', e => { if (e.isPrimary) end(true); });
  addEventListener('pointercancel', () => end(false));
  addEventListener('keydown', e => {
    if (e.key === 'Escape' && drag?.on) { e.stopPropagation(); end(false); }
  }, true);
}
''';
