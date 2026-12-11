/// Patches what is on screen into what was just drawn (`/js/morph.js`).
///
/// Home's parts are drawn whole, as fresh nodes; putting those in with
/// replaceChildren restarted every cover and flashed the page each time a
/// song changed. [morphKids] keeps the nodes that are still right, updates
/// the ones that changed and moves the rest, so only what differs repaints.
///
/// Children are matched by `data-key` where they carry one (a tile, a row)
/// and otherwise in order by tag and first class. A picture box (`data-pic`: a cover or an
/// artist picture) for the same song or artist is kept as it is, its
/// picture included (it may still be loading into it); another is swapped.
/// Handlers set through `el()`'s `on…` props move to the kept node (core.js
/// `on`); listeners added by hand do not, so parts drawn this way use `on`.
const uiMorphJs = r'''
import {on} from '/js/core.js';
import {forgetCover} from '/js/covers.js';

const keyOf = n => n.nodeType === 1 ? n.dataset.key || null : null;

function fits(a, b) {
  if (a.nodeType !== b.nodeType) return false;
  if (a.nodeType !== 1) return true;
  if (a.namespaceURI !== b.namespaceURI || a.tagName !== b.tagName) return false;
  // The first class names the part ('np-main', 'np-next'): a sibling of
  // another part is never patched into this one.
  if ((a.classList[0] || '') !== (b.classList[0] || '')) return false;
  return (a.dataset.pic || '') === (b.dataset.pic || '');
}

/// Makes [old] (on screen) like [fresh] (just drawn); [fresh] is dropped.
export function morph(old, fresh) {
  if (old.nodeType !== 1) { if (old.data !== fresh.data) old.data = fresh.data; return; }
  if (old.dataset.pic) {
    // Same song's cover, or artist's picture: keep it, picture and all.
    forgetCover(fresh);
    if (old.className !== fresh.className) old.className = fresh.className;
    return;
  }
  for (const a of [...old.attributes]) if (!fresh.hasAttribute(a.name)) old.removeAttribute(a.name);
  for (const a of fresh.attributes) if (old.getAttribute(a.name) !== a.value) old.setAttribute(a.name, a.value);
  if (fresh.__on) for (const [t, f] of Object.entries(fresh.__on)) on(old, t, f);
  if (old.__on) for (const t of Object.keys(old.__on)) if (!fresh.__on || !(t in fresh.__on)) old.__on[t] = null;
  morphKids(old, [...fresh.childNodes]);
}

/// Makes [parent]'s children [kids] (nodes, strings, nulls; arrays nest).
export function morphKids(parent, ...kids) {
  const want = kids.flat(Infinity).filter(k => k != null && k !== false)
    .map(k => typeof k === 'string' ? document.createTextNode(k) : k);
  const old = [...parent.childNodes];
  const byKey = new Map();
  for (const o of old) { const k = keyOf(o); if (k && !byKey.has(k)) byKey.set(k, o); }
  const used = new Set();
  let at = 0;
  const out = want.map(n => {
    const k = keyOf(n);
    let m = null;
    if (k) m = byKey.get(k) || null;
    else {
      // The next unkeyed node that fits: one that changed kind (a cover
      // that became a picture) is skipped, not the end of matching.
      for (let j = at; j < old.length; j++) {
        const o = old[j];
        if (used.has(o) || keyOf(o) || !fits(o, n)) continue;
        m = o; at = j + 1; break;
      }
    }
    if (!m || used.has(m) || !fits(m, n)) return n;
    used.add(m);
    morph(m, n);
    return m;
  });
  for (let i = 0; i < out.length; i++) if (parent.childNodes[i] !== out[i]) parent.insertBefore(out[i], parent.childNodes[i] || null);
  while (parent.childNodes.length > out.length) parent.lastChild.remove();
}

/// [morphKids] by element id.
export const morphFill = (id, ...kids) => morphKids(typeof id === 'string' ? document.getElementById(id) : id, ...kids);
''';
