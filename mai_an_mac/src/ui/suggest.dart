/// Recent searches and inline completion (`/js/suggest.js`, 5.1), shared by
/// Home's search field and the Search page's.
///
/// What was searched is kept in this browser (newest first) and merged with
/// the phone's own list where a page has it. While typing, the rest of the
/// newest search that starts with the words so far shows faintly after the
/// cursor; Tab takes it.
const uiSuggestJs = r'''
import {el, icon} from '/js/core.js';

const KEY = 'maian.recentSearches', MAX = 20;
const fold = s => String(s || '').trim().toLowerCase();

function stored() {
  try { const v = JSON.parse(localStorage.getItem(KEY) || '[]'); return Array.isArray(v) ? v.filter(x => typeof x === 'string') : []; }
  catch (_) { return []; }
}

/// Recent searches, newest first, without repeats; [more] (the phone's)
/// after this browser's own.
export function recentSearches(more = []) {
  const seen = new Set(), out = [];
  for (const q of [...stored(), ...more]) {
    const t = String(q || '').trim(), k = fold(t);
    if (!t || seen.has(k)) continue;
    seen.add(k); out.push(t);
  }
  return out;
}

export function rememberSearch(q) {
  const t = String(q || '').trim();
  if (t.length < 2) return;
  const rest = stored().filter(x => fold(x) !== fold(t));
  try { localStorage.setItem(KEY, JSON.stringify([t, ...rest].slice(0, MAX))); } catch (_) {}
}

export function forgetSearch(q) {
  try { localStorage.setItem(KEY, JSON.stringify(stored().filter(x => fold(x) !== fold(q)))); } catch (_) {}
}

/// The newest recent search that starts with [q] and is longer, or ''.
export function completionFor(q, list) {
  const f = String(q || '').toLowerCase();
  if (!f.trim()) return '';
  return list.find(r => r.length > f.length && r.toLowerCase().startsWith(f)) || '';
}

/// Recent searches that hold [q] (all of them when it is empty), less one
/// that is exactly [q].
export function matchingRecent(q, list, n = 5) {
  const f = fold(q);
  return list.filter(r => fold(r) !== f && (!f || fold(r).includes(f))).slice(0, n);
}

/// Draws a completion faintly after what is typed in [input], whose parent
/// must be positioned. `set(full)` shows the part of [full] past what is
/// typed; `rest` is that part, and Tab puts [full] in, as it was searched.
export function ghostText(input) {
  const host = input.parentElement;
  const g = el('div', {class: 'sug-ghost', 'aria-hidden': 'true'});
  host.append(g);
  const api = {
    rest: '', full: '',
    set(full) {
      api.full = full || '';
      api.rest = api.full.toLowerCase().startsWith(input.value.toLowerCase()) ? api.full.slice(input.value.length) : '';
      const caretAtEnd = input.selectionStart === input.value.length && input.selectionEnd === input.value.length;
      if (!api.rest || !caretAtEnd || input.scrollWidth > input.clientWidth + 1) { g.hidden = true; return; }
      const cs = getComputedStyle(input);
      g.style.left = (input.offsetLeft + parseFloat(cs.paddingLeft) + parseFloat(cs.borderLeftWidth)) + 'px';
      g.style.top = input.offsetTop + 'px';
      g.style.height = input.offsetHeight + 'px';
      g.style.width = Math.max(0, input.clientWidth - parseFloat(cs.paddingLeft)) + 'px';
      g.style.font = cs.font;
      g.style.letterSpacing = cs.letterSpacing;
      g.replaceChildren(el('span', {class: 'sug-typed'}, input.value), el('mark', {}, api.rest));
      g.hidden = false;
    },
    /// Takes the completion into the field; true when there was one.
    accept() {
      if (!api.rest) return false;
      input.value = api.full;
      api.set('');
      input.dispatchEvent(new Event('input', {bubbles: true}));
      const end = input.value.length; input.setSelectionRange(end, end);
      return true;
    },
  };
  g.hidden = true;
  return api;
}

/// A row of the Recent searches section.
export function recentRow(q, {on, id, onPick, onForget}) {
  return el('div', {class: 'sug-row omni-row' + (on ? ' on' : ''), role: 'option', id, 'aria-selected': String(!!on),
    onmousedown: e => e.preventDefault(), onclick: () => onPick(q)},
    icon('clock'), el('span', {class: 'grow ell'}, q),
    onForget ? el('button', {class: 'sug-x', type: 'button', title: 'Forget this search', 'aria-label': 'Forget “' + q + '”', tabindex: '-1',
      onmousedown: e => e.preventDefault(), onclick: e => { e.stopPropagation(); onForget(q); }}, '×') : null);
}
''';
