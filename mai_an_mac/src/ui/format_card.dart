/// The one card a file type and bitrate are chosen on (5.3), wherever a
/// quality is: Settings, Devices & Sync, the player. `/js/formats.js`, which
/// it reads, is the core's format table.
const String uiFormatCardJs = r'''
import {el, size} from '/js/core.js';
import {FORMATS} from '/js/formats.js';

export const formatOf = wire => FORMATS.find(f => f.wire === wire) || null;
const nearest = (list, kbps) => list.reduce((a, b) => Math.abs(b.kbps - kbps) < Math.abs(a.kbps - kbps) ? b : a);

/// A row of types and, under it, the bitrates of the one chosen; a type
/// with one file to it says what that is there. [offers] are the wires to
/// choose from, [value] the one in use, [usual] the household's default,
/// which is marked. [original] says what the file itself is, [sizes] are
/// bytes by wire, [details] texts by wire. [auto], {label, say}, adds a
/// choice of none (null). [wait] ms pass before onPick hears of a choice,
/// so going through a type to its bitrate is one. onPick may return false:
/// it goes back. [marks], (is) => node, are the devices whose quality [is].
export function formatCard({value, offers, usual, original, sizes = {}, details = {}, auto, wait = 0, label = 'Quality', marks, onPick}) {
  const all = offers.map(formatOf).filter(Boolean), card = el('div', {class: 'fcard', role: 'group', 'aria-label': label});
  // The rows stay while their choices are drawn anew, so the pills slide.
  const types = el('div', {class: 'seg fc-types'}), rateSeg = el('div', {class: 'seg fc-rates'}), more = el('div', {class: 'fc-more'}, rateSeg);
  card.append(types, more);
  let now = value ?? null, kept = now, timer = 0;
  const pick = async v => {
    if (v === now) return;
    now = v; paint();
    clearTimeout(timer);
    const tell = async () => {
      if (now === kept) return;
      const asked = now, ok = await onPick(asked);
      if (ok !== false) kept = asked;
      else if (now === asked) { now = kept; paint(); }
    };
    if (wait) timer = setTimeout(tell, wait); else await tell();
  };
  // A type starts at the default when that is of it, else at the bitrate
  // nearest the one before.
  const first = family => {
    const of = all.filter(f => f.family === family);
    return (of.find(f => f.wire === usual) || (of.length > 1 ? nearest(of, (formatOf(now) || {}).kbps || (formatOf(usual) || {}).kbps || 192) : of[0])).wire;
  };
  const chip = (text, on, isUsual, run, says, is) => el('button', {type: 'button', class: (on ? 'on' : '') + (isUsual ? ' usual' : ''), 'aria-pressed': String(on),
    title: isUsual ? 'The default' : null, 'aria-label': (says || text) + (isUsual ? ', the default' : ''), onclick: run}, text, is && marks ? marks(is) : null);
  const paint = () => {
    const held = card.contains(document.activeElement) ? document.activeElement.textContent : null;
    const f = formatOf(now), families = [...new Map(all.map(x => [x.family, x.type]))], rates = f ? all.filter(x => x.family === f.family && x.kbps).sort((a, b) => a.kbps - b.kbps) : [];
    const u = formatOf(usual), facts = f ? [details[f.wire], sizes[f.wire] ? '~' + size(sizes[f.wire]) : null].filter(Boolean).join(' · ') : '';
    types.replaceChildren(...[
        auto ? chip(auto.label, now == null, false, () => pick(null)) : null,
        ...families.map(([family, type]) => chip(type, !!f && f.family === family, !!u && u.family === family, () => { if (!f || f.family !== family) pick(first(family)); }, null, w => formatOf(w)?.family === family))].filter(Boolean));
    rateSeg.replaceChildren(...rates.map(x => chip(String(x.kbps), x.wire === now, x.wire === usual, () => pick(x.wire), x.kbps + ' kbps', w => w === x.wire)));
    rateSeg.hidden = !rates.length;
    while (rateSeg.nextSibling) rateSeg.nextSibling.remove();
    more.append(...[
        rates.length ? el('span', {class: 'fc-unit'}, 'kbps') : null,
        el('span', {class: 'fc-say'}, !f ? auto.say || '' : f.wire === 'original' ? original || facts || f.says : facts || (rates.length ? '' : f.says)),
        f && f.wire === usual ? el('span', {class: 'fc-tag'}, 'Default') : null].filter(Boolean));
    if (held) [...card.querySelectorAll('button')].find(b => b.textContent === held)?.focus();
  };
  paint();
  return card;
}
''';
