/// Every `<select>` opens the page's own menu (5.3) in place of the
/// desktop's square list. The select stays what it was, value and change
/// event included, so no page has to do anything for it.
const String uiSelectJs = r'''
import {openMenu, openPicker, closeMenu} from '/js/core.js';

const ours = e => {
  const s = e.target.closest?.('select');
  return s && !s.multiple && s.size < 2 && !s.disabled ? s : null;
};
const isOpen = s => s.getAttribute('aria-expanded') === 'true';

/// Opens [s]; `s._marks` says what stands beside each choice.
export function openSelect(s) {
  const all = [...s.options].filter(o => !o.hidden), take = o => {
    if (o.selected) return;
    s.selectedIndex = o.index;
    for (const t of ['input', 'change']) s.dispatchEvent(new Event(t, {bubbles: true}));
  };
  const items = all.map(o => ({label: o.label, on: o.selected, tick: true, icon: o.selected ? 'check' : null, disabled: o.disabled, mark: s._marks?.(o.value), run: () => take(o),
    sub: o.parentElement.label && o.parentElement.label !== 'All' ? o.parentElement.label : null}));
  if (all.length > 14) openPicker(s, {items, placeholder: 'Find'});
  else openMenu(s, items.map(({sub, tick, ...it}) => it));
  const pop = document.querySelector('.menu-pop');
  if (!pop) return;
  pop.classList.add('for-select');
  if (s.closest('.modal-scrim')) pop.style.zIndex = 90;
  pop.querySelector('.mi.on')?.focus({preventScroll: true});
}

export function initSelect() {
  // A phone's own wheel is the better one under a finger.
  if (!matchMedia('(pointer:fine)').matches) return;
  addEventListener('mousedown', e => {
    const s = e.button === 0 && ours(e);
    if (!s) return;
    e.preventDefault();
    if (isOpen(s)) closeMenu(true); else { s.focus(); openSelect(s); }
  });
  addEventListener('keydown', e => {
    const s = ours(e);
    if (!s || e.defaultPrevented || e.ctrlKey || e.metaKey || ![' ', 'Enter', 'ArrowDown', 'ArrowUp'].includes(e.key)) return;
    e.preventDefault();
    if (!isOpen(s)) openSelect(s);
  });
}
''';
