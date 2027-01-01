/// Shared Phase B UI components (`/js/components.js`):
/// confirm dialog (phone-sourced via RPC), slide-over sheet, data table,
/// and manifest-driven form renderer.
const uiComponentsJs = r'''
import {el, icon, btn, badge, empty, more, closeMenu, openMenu, popper, notify, hl, post, size, notice} from '/js/core.js';
import {getConfirmSpec, formatConfirm} from '/js/rpc.js';
import {formatCard} from '/js/format_card.js';

let openOverlays = 0;
export function hasOpenOverlay() { return openOverlays > 0; }

// ── Confirm dialog ──
/// Show an accessible modal confirmation dialog and resolve true/false.
export function confirmPrompt({title = 'Confirm', message = '', confirm = 'Confirm', cancel = 'Cancel', danger = false} = {}) {
  closeMenu();
  return new Promise(resolve => {
    const prevFocus = document.activeElement;
    let settled = false;
    const finish = ok => {
      if (settled) return;
      settled = true;
      openOverlays = Math.max(0, openOverlays - 1);
      document.removeEventListener('keydown', onKey, true);
      scrim.remove();
      if (prevFocus && prevFocus.isConnected && prevFocus.focus) prevFocus.focus();
      resolve(ok);
    };
    const onKey = e => {
      if (e.key === 'Escape') { e.preventDefault(); e.stopImmediatePropagation(); finish(false); }
    };
    const cancelBtn = btn(cancel, () => finish(false), 'ghost');
    const okBtn = btn(confirm, () => finish(true), danger ? 'danger' : 'primary');
    const dialog = el('div', {class: 'modal', role: 'alertdialog', 'aria-modal': 'true', 'aria-label': title},
      el('div', {class: 'modal-head'},
        el('div', {class: 'ico ' + (danger ? 'bad' : 'acc')}, icon(danger ? 'alert' : 'info')),
        el('h2', {}, title)),
      message ? el('div', {class: 'modal-body'}, message) : null,
      el('div', {class: 'modal-foot'}, cancelBtn, okBtn));
    const scrim = el('div', {class: 'modal-scrim', onclick: e => { if (e.target === scrim) finish(false); }}, dialog);
    openOverlays++;
    document.body.append(scrim);
    document.addEventListener('keydown', onKey, true);
    (danger ? cancelBtn : okBtn).focus();
  });
}

/// Ask confirmation using the phone's canonical text (`ui.confirms` RPC),
/// falling back cleanly when offline or talking to a protocol 1 phone.
export async function confirmAction(key, {vars = {}, fallback = {}} = {}) {
  const remote = await getConfirmSpec(key);
  const spec = formatConfirm(remote || fallback, vars);
  return confirmPrompt(spec);
}

// ── One line of text ──
/// Asks for a name or a number; resolves to what was typed, or null.
export function askText({title = '', hint = '', note = '', value = '', ok = 'Save', number = false} = {}) {
  closeMenu();
  return new Promise(resolve => {
    const prevFocus = document.activeElement;
    let settled = false;
    const finish = v => {
      if (settled) return;
      settled = true;
      openOverlays = Math.max(0, openOverlays - 1);
      document.removeEventListener('keydown', onKey, true);
      scrim.remove();
      if (prevFocus && prevFocus.isConnected && prevFocus.focus) prevFocus.focus();
      resolve(v);
    };
    const onKey = e => {
      if (e.key === 'Escape') { e.preventDefault(); e.stopImmediatePropagation(); finish(null); }
    };
    const input = el('input', {type: 'text', value, placeholder: hint, 'aria-label': title, maxlength: number ? '12' : '80',
      inputmode: number ? 'decimal' : null, autocomplete: 'off', style: 'width:100%'});
    const form = el('form', {class: 'modal', role: 'dialog', 'aria-modal': 'true', 'aria-label': title,
      onsubmit: e => { e.preventDefault(); finish(input.value); }},
      el('div', {class: 'modal-head'}, el('h2', {}, title)),
      el('div', {class: 'modal-body'}, input, note ? el('div', {class: 'tiny mute', style: 'margin-top:6px'}, note) : null),
      el('div', {class: 'modal-foot'}, el('button', {type: 'button', class: 'ghost', onclick: () => finish(null)}, 'Cancel'), el('button', {type: 'submit', class: 'primary'}, ok)));
    const scrim = el('div', {class: 'modal-scrim', onclick: e => { if (e.target === scrim) finish(null); }}, form);
    openOverlays++;
    document.body.append(scrim);
    document.addEventListener('keydown', onKey, true);
    input.focus();
    input.select();
  });
}

// ── Slide-over sheet ──
/// Open a reusable slide-over drawer sheet with Esc/backdrop close and focus restore.
export function openSheet({title = '', subtitle = '', body = null, actions = [], onClose = null, width = null} = {}) {
  closeMenu();
  const prevFocus = document.activeElement;
  let closed = false;
  const titleEl = el('h2', {}, title);
  const subEl = el('div', {class: 'small mute'}, subtitle);
  const bodyEl = el('div', {class: 'sheet-body'});
  const footEl = el('div', {class: 'sheet-foot'});

  const setBody = content => {
    bodyEl.replaceChildren(...(Array.isArray(content) ? content : [content]).filter(x => x != null && x !== false));
  };
  const setActions = items => {
    const list = (items || []).filter(Boolean);
    footEl.hidden = !list.length;
    footEl.replaceChildren(...list);
  };

  if (body != null) setBody(body);
  setActions(actions);

  const close = () => {
    if (closed) return;
    closed = true;
    openOverlays = Math.max(0, openOverlays - 1);
    document.removeEventListener('keydown', onKey, true);
    scrim.remove();
    panel.remove();
    if (onClose) onClose();
    if (prevFocus && prevFocus.isConnected && prevFocus.focus) prevFocus.focus();
  };
  const onKey = e => {
    if (e.key === 'Escape') { e.preventDefault(); e.stopImmediatePropagation(); close(); }
  };

  const closeBtn = el('button', {class: 'ghost icon', type: 'button', title: 'Close (Esc)', 'aria-label': 'Close', onclick: close}, icon('x'));
  const panel = el('aside', {class: 'sheet open', role: 'dialog', 'aria-modal': 'true', 'aria-label': title || 'Details', style: width ? 'width:' + width : null},
    el('div', {class: 'sheet-head'}, el('div', {class: 'grow'}, titleEl, subEl), closeBtn),
    bodyEl,
    footEl);
  const scrim = el('div', {class: 'sheet-scrim open', onclick: close});

  openOverlays++;
  document.body.append(scrim, panel);
  document.addEventListener('keydown', onKey, true);
  setTimeout(() => closeBtn.focus(), 0);

  return {
    el: panel,
    bodyEl,
    close,
    setBody,
    setActions,
    setTitle: t => { titleEl.textContent = t; panel.setAttribute('aria-label', t || 'Details'); },
    setSubtitle: t => { subEl.textContent = t || ''; },
  };
}

// ── Folder and file chooser (5.0 A5) ──
/// The page's own chooser, in place of the system's dialogs: it browses
/// this computer's disk through `/api/fs/list`, so it works on any OS and
/// from another device. Resolves the chosen folder's path (`files` false),
/// a list of file paths (`files` true), or null when cancelled. `memo`
/// remembers where it was left, per use.
export function choosePath({title = 'Choose a folder', files = false, multiple = false, ext = [], confirm = null, start = null, memo = null} = {}) {
  return new Promise(resolve => {
    const key = memo ? 'mai.choose.' + memo : null;
    let here = null, picked = new Set(), done = false, seq = 0;
    const finish = v => { if (done) return; done = true; sh.close(); resolve(v); };
    const okBtn = btn(confirm || (files ? 'Choose' : 'Choose this folder'), () => {
      if (files) { if (picked.size) finish([...picked]); }
      else if (here) finish(here.path);
    }, 'primary');
    const sh = openSheet({title, subtitle: '', width: '560px',
      actions: [btn('Cancel', () => finish(null), 'ghost'), okBtn],
      onClose: () => { if (!done) { done = true; resolve(null); } }});
    const go = async path => {
      const mine = ++seq;
      const r = await post('/api/fs/list', {path, files, ext});
      if (mine !== seq || done || !r._ok) return;
      here = r;
      if (files) picked = new Set([...picked].filter(p => p.startsWith(r.path + '/')));
      if (key) localStorage.setItem(key, r.path);
      draw();
    };
    const join = name => (here.path === '/' ? '' : here.path) + '/' + name;
    const crumbs = () => {
      const parts = here.path.split('/').filter(Boolean);
      const out = [el('button', {class: 'fb-crumb', type: 'button', onclick: () => go('/')}, '/')];
      parts.forEach((part, i) => {
        if (i) out.push(el('span', {class: 'fb-sep', 'aria-hidden': 'true'}, '/'));
        const to = '/' + parts.slice(0, i + 1).join('/');
        out.push(el('button', {class: 'fb-crumb' + (i === parts.length - 1 ? ' on' : ''), type: 'button', onclick: () => go(to)}, part));
      });
      return el('nav', {class: 'fb-crumbs', 'aria-label': 'Folder'}, ...out);
    };
    const draw = () => {
      const typed = el('input', {class: 'fb-go mono', type: 'text', value: here.path, spellcheck: 'false', 'aria-label': 'Go to a folder',
        onkeydown: e => { if (e.key === 'Enter') { e.preventDefault(); go(e.target.value); } }});
      const rows = [];
      if (here.parent) rows.push(el('button', {class: 'fb-row up', type: 'button', onclick: () => go(here.parent)}, icon('undo'), el('span', {class: 'n'}, 'Up one folder')));
      for (const d of here.dirs) {
        rows.push(el('button', {class: 'fb-row', type: 'button', onclick: () => go(join(d))}, icon('folder'), el('span', {class: 'n'}, d), icon('chev')));
      }
      for (const f of here.files || []) {
        const path = join(f.name), on = picked.has(path);
        rows.push(el('button', {class: 'fb-row file' + (on ? ' on' : ''), type: 'button', 'aria-pressed': on ? 'true' : 'false',
          onclick: () => {
            if (!multiple) picked.clear();
            if (on) picked.delete(path); else picked.add(path);
            if (!multiple && picked.size) { finish([path]); return; }
            draw();
          }}, icon(on ? 'check' : 'file'), el('span', {class: 'n'}, f.name), el('span', {class: 's'}, size(f.size))));
      }
      const nothing = !here.dirs.length && !(here.files || []).length;
      sh.setSubtitle(files ? (picked.size ? picked.size + ' chosen' : (multiple ? 'Choose one or more' : 'Choose one')) : '');
      okBtn.disabled = files ? !picked.size : false;
      okBtn.hidden = files && !multiple;
      if (files) okBtn.textContent = (confirm || 'Choose') + (picked.size > 1 ? ' ' + picked.size : '');
      sh.setBody([
        el('div', {class: 'fb-places'}, ...here.places.map(p => el('button', {class: 'chip' + (p.path === here.path ? ' on' : ''), type: 'button', onclick: () => go(p.path)}, icon(p.path === '/' ? 'disk' : 'folder'), p.name))),
        crumbs(),
        typed,
        here.error ? notice('warn', 'alert', here.error) : null,
        el('div', {class: 'fb-list', role: 'list'}, ...rows,
          nothing && !here.error ? el('div', {class: 'fb-none small mute'}, files ? 'No folders or ' + (ext.length ? ext.join(', ') + ' ' : '') + 'files here.' : 'No folders inside.') : null,
          here.more ? el('div', {class: 'fb-none small mute'}, here.more + ' more not shown. Type a path above to go straight there.') : null),
      ]);
    };
    go(start || (key && localStorage.getItem(key)) || '');
  });
}

// ── Reusable data table ──
/// Render a sortable, selectable table. Every cell is DOM-constructed (never raw HTML).
export function dataTable({
  columns = [],
  rows = [],
  rowKey = (r, i) => String(i),
  sort = null,
  onSort = null,
  selected = null,
  playingKey = null,
  onRowClick = null,
  onRowDoubleClick = null,
  rowMenu = null,
  emptyState = null,
  className = 'tracks',
} = {}) {
  const thead = el('thead', {}, el('tr', {},
    ...columns.map(col => {
      const sortable = !!(col.sortKey && onSort);
      const on = sortable && sort && sort.key === col.sortKey;
      const cls = [col.className || '', sortable ? 'sort' : '', on ? 'on' + (sort.desc ? ' desc' : '') : ''].filter(Boolean).join(' ');
      return el('th', {
        class: cls || null,
        style: col.align ? 'text-align:' + col.align : null,
        'aria-sort': on ? (sort.desc ? 'descending' : 'ascending') : null,
        onclick: sortable ? () => onSort(col.sortKey) : null,
      }, col.label || '');
    }),
    rowMenu ? el('th', {class: 'x'}) : null));

  const tbody = el('tbody');
  if (!rows.length) {
    const span = columns.length + (rowMenu ? 1 : 0);
    tbody.append(el('tr', {}, el('td', {colspan: span}, emptyState || empty('search', 'Nothing here', ''))));
  } else {
    rows.forEach((row, i) => {
      const key = rowKey(row, i);
      const isSel = !!(selected && selected.has(key));
      const isPlay = playingKey != null && key === playingKey;
      const tr = el('tr', {
        'data-key': key,
        'data-i': i,
        class: [isSel ? 'sel' : '', isPlay ? 'playing' : '', row.missing ? 'missing' : ''].filter(Boolean).join(' ') || null,
        onclick: onRowClick ? e => onRowClick(e, row, i) : null,
        ondblclick: onRowDoubleClick ? e => onRowDoubleClick(e, row, i) : null,
      },
        ...columns.map(col => {
          const val = col.render ? col.render(row, i, {selected: isSel, playing: isPlay}) : row[col.key];
          return el('td', {
            class: col.cellClass || col.className || null,
            style: col.align ? 'text-align:' + col.align : null,
          }, val == null ? '' : val);
        }),
        rowMenu ? el('td', {class: 'x'}, more(b => rowMenu(b, row, i), 'Row actions')) : null);
      tbody.append(tr);
    });
  }
  return el('table', {class: className}, thead, tbody);
}

// ── The phone's settings look (5.3) ──
/// An explanation behind an ⓘ, as on the phone.
export function infoButton(title, text) {
  const b = el('button', {type: 'button', class: 'ghost icon info-btn', 'aria-label': 'About ' + title, 'aria-haspopup': 'dialog', 'aria-expanded': 'false'}, icon('info'));
  return popper(b, a => {
    const r = a.getBoundingClientRect();
    openMenu(a, [{el: el('div', {class: 'info-pop'}, el('b', {}, title), ...String(text).split('\n\n').map(t => el('p', {}, t)))}], {x: r.left, y: r.bottom + 4});
  });
}

/// A card of rows under its name, as the phone's SettingsSection.
export function section(title, info, ...rows) {
  return el('section', {class: 'set-sect'},
    title ? el('div', {class: 'head'}, el('h2', {}, title), info ? infoButton(title, info) : null) : null,
    el('div', {class: 'card'}, ...rows));
}

export const opened = new Set();

/// A row that opens to [body] in place, as on the phone, with an icon when
/// it has one. [id] keeps it open while the page redraws, and is where
/// `#settings/<id>` lands.
export function fold(id, {ic, lead, title, sub, right, onOpen}, ...body) {
  const isOpen = opened.has(id);
  const d = el('details', {class: 'fr' + (isOpen ? ' was-open' : ''), id: 'set-' + id, open: isOpen},
    el('summary', {}, lead || (ic ? el('div', {class: 'thumb acc'}, icon(ic)) : null),
      el('div', {class: 't'}, el('b', {}, title), sub ? el('small', {}, sub) : null),
      right ? el('div', {class: 'end small mute'}, right) : null),
    el('div', {class: 'fr-body'}, ...body));
  d.addEventListener('toggle', () => {
    if (!d.isConnected) return;
    d.classList.remove('was-open');
    if (!d.open) { opened.delete(id); return; }
    const now = !opened.has(id);
    opened.add(id);
    if (now && onOpen) onOpen();
  });
  return d;
}

/// A row with its words, and what changes it at the end.
export const row = (ic, title, text, ...right) => el('div', {class: 'opt'}, ic ? el('div', {class: 'thumb acc'}, icon(ic)) : null,
  el('div', {}, el('div', {class: 't'}, title), text ? el('div', {class: 'x'}, text) : null),
  right.some(Boolean) ? el('div', {class: 'btns'}, ...right) : null);

/// A whole row that opens something.
export const navRow = (ic, title, text, run) => el('button', {type: 'button', class: 'opt nav', onclick: run},
  el('div', {class: 'thumb acc'}, icon(ic)), el('div', {}, el('div', {class: 't'}, title), text ? el('div', {class: 'x'}, text) : null));

/// A block written as a card with its head inside, turned into a section:
/// its words go behind the ⓘ, and each row gets the icon it names.
export function asSection(b) {
  for (const row of b.querySelectorAll('[data-ic]')) row.prepend(el('div', {class: 'thumb acc'}, icon(row.dataset.ic)));
  if (!b.classList.contains('card') || b.classList.contains('syncline')) return;
  const head = b.querySelector(':scope>.head'), sub = head && head.querySelector('.sub');
  const card = el('div', {class: 'card'}, ...[...b.children].filter(c => c !== head));
  b.classList.replace('card', 'set-sect');
  if (head) {
    const h2 = head.querySelector('h2'), right = head.querySelector('.right');
    if (sub) b.dataset.keywords += ' ' + sub.textContent.toLowerCase();
    head.replaceChildren(h2, ...(sub ? [infoButton(h2.textContent.trim(), sub.textContent)] : []), ...(right ? [right] : []));
  }
  b.append(card);
}

// ── Form from manifest (B3 Settings / B4 DSP) ──
// Two or three short names fit side by side.
const inSlider = o => Array.isArray(o) && o.length > 1 && o.length < 4 && o.every(x => x && x.label) && o.reduce((n, x) => n + x.label.length, 0) < 34;
// The folds someone opened, kept over a redraw.
const openFolds = new Set();
/// Render manifest sections into interactive controls with ⓘ help, constraints,
/// phone-provided confirm prompts, write-only secrets, and `phoneOnly` reasons.
export function renderManifestForm(sections = [], {
  values = {},
  onChange = async () => true,
  onAction = async () => {},
  disabled = false,
  busyKeys = null,
  highlight = null,
  rowIds = false,
  showReset = false,
} = {}) {
  const wrap = el('div', {class: 'mf-root'});
  const terms = (Array.isArray(highlight) ? highlight : String(highlight || '').toLowerCase().split(/\s+/)).filter(Boolean);
  const hits = text => !!text && terms.some(t => String(text).toLowerCase().includes(t));

  for (const sec of sections) {
    const card = el('div', {class: 'card'}), sect = el('section', {class: 'set-sect mf-sec'});
    // sec.right: nodes for the head's right side; sec.footer: a node after the rows.
    if (sec.title) sect.append(el('div', {class: 'head'},
      el('h2', {}, hl(sec.title, terms)), sec.subtitle ? infoButton(sec.title, sec.subtitle) : null,
      sec.right ? el('div', {class: 'right'}, sec.right) : null));

    const draw = (field, into) => {
      const key = field.key;
      const val = values[key] !== undefined ? values[key] : field.value;
      const isPhoneOnly = !!field.phoneOnly;
      const isBusy = !!(busyKeys && busyKeys.has(key));
      const isDisabled = disabled || isPhoneOnly || isBusy || !!field.disabled;
      const c = field.constraints || {};

      const about = [field.help, isPhoneOnly ? field.phoneOnlyReason : null].filter(Boolean).join('\n\n');
      const helpBtn = about ? infoButton(field.label || key, about) : null;

      // A search that matched only the help text opens it.
      const helpBox = field.help ? el('div', {class: 'mf-help', hidden: !(hits(field.help) && !hits(field.label))}, hl(field.help, terms)) : null;

      const meta = el('div', {class: 'mf-meta'},
        el('div', {class: 't'},
          el('span', {}, hl(field.label || key, terms)),
          helpBtn,
          null),
        field.description ? el('div', {class: 'x'}, field.description) : null,
        helpBox);

      const maybeConfirm = async nextVal => {
        if (!field.confirm) return true;
        const spec = typeof field.confirm === 'string'
          ? {title: field.label || 'Confirm', message: field.confirm, confirm: 'Apply', cancel: 'Cancel'}
          : field.confirm;
        if (spec.whenValue !== undefined && spec.whenValue !== nextVal) return true;
        return confirmPrompt(spec);
      };

      let ctl = null;
      const type = field.type || 'string';

      if (isPhoneOnly && type === 'string') {
        // Its text is above; a box nobody can type in says nothing more.
        ctl = el('span', {class: 'small mute'}, 'On the phone');
      } else if (type === 'bool') {
        const input = el('input', {type: 'checkbox', checked: !!val, disabled: isDisabled});
        input.addEventListener('change', async () => {
          const next = input.checked;
          if (!await maybeConfirm(next)) { input.checked = !next; return; }
          const ok = await onChange(key, next, field);
          if (ok === false) input.checked = !next;
        });
        ctl = el('label', {class: 'switch'}, input, el('span', {}));
      } else if (field.formats) {
        // Its qualities, on the one card; '' stands for its Automatic.
        const opts = field.options || [], auto = opts.find(o => o.value === '');
        ctl = formatCard({
          label: field.label || key, value: val === '' ? null : val, usual: field.usual, offers: opts.map(o => o.value).filter(Boolean),
          auto: auto ? {label: auto.label, say: auto.say || ''} : null, wait: 900,
          onPick: async v => await maybeConfirm(v ?? '') ? onChange(key, v ?? '', field) : false,
        });
        if (isDisabled) ctl.querySelectorAll('button').forEach(b => { b.disabled = true; });
      } else if (type === 'enum' && inSlider(field.options)) {
        // A few short choices slide, as on the phone.
        let now = val;
        const seg = el('div', {class: 'seg', role: 'group', 'aria-label': field.label || key}, ...field.options.map(o => el('button', {type: 'button', disabled: isDisabled, onclick: async () => {
          if (o.value === now || !await maybeConfirm(o.value)) return;
          const was = now;
          paint(o.value);
          if (await onChange(key, o.value, field) === false) paint(was);
        }}, o.label)));
        const paint = v => {
          now = v;
          [...seg.children].forEach((b, i) => { const on = field.options[i].value === v; b.classList.toggle('on', on); b.setAttribute('aria-pressed', String(on)); });
        };
        paint(val);
        ctl = seg;
      } else if (type === 'enum' || type === 'select') {
        const opts = [...(field.options || c.options || [])];
        if (val != null && val !== '' && !opts.some(o => String(typeof o === 'object' ? o.value : o) === String(val))) opts.push({value: val, label: String(val)});
        const sel = el('select', {disabled: isDisabled, 'aria-label': field.label || key},
          ...opts.map(o => {
            const ov = typeof o === 'object' ? o.value : o;
            const ol = typeof o === 'object' ? (o.label || String(ov)) : String(o);
            return el('option', {value: String(ov), selected: String(ov) === String(val) ? '' : null}, ol);
          }));
        let prev = sel.value;
        sel.addEventListener('change', async () => {
          const raw = sel.value;
          const match = opts.find(o => String(typeof o === 'object' ? o.value : o) === raw);
          const next = match && typeof match === 'object' ? match.value : raw;
          if (!await maybeConfirm(next)) { sel.value = prev; return; }
          const ok = await onChange(key, next, field);
          if (ok === false) sel.value = prev; else prev = sel.value;
        });
        ctl = sel;
      } else if (type === 'slider' || type === 'range') {
        const min = c.min ?? 0, max = c.max ?? 100, step = c.step ?? 1, share = max <= 1;
        const said = v => share ? Math.round(v * 100) + '%' : v + (c.unit || '');
        const out = el('span', {class: 'small num mf-val'}, said(val ?? min));
        const range = el('input', {type: 'range', min: String(min), max: String(max), step: String(step), value: String(val ?? min), disabled: isDisabled, 'aria-label': field.label || key});
        range.addEventListener('input', () => { out.textContent = said(range.value); });
        range.addEventListener('change', async () => {
          const next = Number(range.value);
          if (!await maybeConfirm(next)) { range.value = String(val ?? min); out.textContent = said(range.value); return; }
          await onChange(key, next, field);
        });
        ctl = el('div', {class: 'mf-range'}, range, out);
      } else if (type === 'number' || type === 'int' || type === 'float') {
        const input = el('input', {
          type: 'number',
          value: val == null ? '' : String(val),
          min: c.min != null ? String(c.min) : null,
          max: c.max != null ? String(c.max) : null,
          step: c.step != null ? String(c.step) : (type === 'int' ? '1' : 'any'),
          disabled: isDisabled,
          style: 'width:110px',
          'aria-label': field.label || key,
        });
        const commit = async () => {
          const n = type === 'int' ? parseInt(input.value, 10) : parseFloat(input.value);
          if (Number.isNaN(n)) { input.value = val == null ? '' : String(val); return; }
          if ((c.min != null && n < c.min) || (c.max != null && n > c.max)) {
            notify('Must be between ' + (c.min ?? '−∞') + ' and ' + (c.max ?? '∞'), {kind: 'problem'});
            input.value = val == null ? '' : String(val);
            return;
          }
          if (!await maybeConfirm(n)) { input.value = val == null ? '' : String(val); return; }
          const ok = await onChange(key, n, field);
          if (ok === false) input.value = val == null ? '' : String(val);
        };
        input.addEventListener('change', commit);
        ctl = el('div', {class: 'row', style: 'gap:6px'}, input, c.unit ? el('span', {class: 'tiny mute'}, c.unit) : null);
      } else if (type === 'secret') {
        const isSet = !!(field.isSet || val === true);
        const input = el('input', {
          type: 'password',
          placeholder: isSet ? 'Saved. Type to replace' : (field.placeholder || 'Enter value'),
          autocomplete: 'off',
          disabled: isDisabled,
          style: 'min-width:190px',
          'aria-label': field.label || key,
        });
        const saveBtn = btn('Set', async () => {
          const v = input.value;
          if (!v) { input.focus(); return; }
          if (!await maybeConfirm(v)) return;
          const ok = await onChange(key, v, field);
          if (ok !== false) input.value = '';
        }, 'ghost');
        saveBtn.disabled = isDisabled;
        const clearBtn = isSet ? btn('Clear', async () => {
          const ok = await confirmAction('settings.clear_secret', {
            vars: {name: field.label || key},
            fallback: {title: 'Clear saved credential?', message: 'Removes "' + (field.label || key) + '" from the phone.', confirm: 'Clear', cancel: 'Cancel', danger: true},
          });
          if (!ok) return;
          await onChange(key, null, field);
        }, 'ghost danger') : null;
        if (clearBtn) clearBtn.disabled = isDisabled;
        ctl = el('div', {class: 'mf-secret'},
          input, saveBtn, clearBtn);
      } else if (type === 'action') {
        const b = btn(field.actionLabel || field.label || 'Run', async () => {
          if (!await maybeConfirm(true)) return;
          await onAction(key, field);
        }, field.danger ? 'danger' : 'ghost');
        b.disabled = isDisabled;
        ctl = b;
      } else if (field.multiline || (field.presets && field.presets.length)) {
        // Long text (the Jarvis directive): typed or picked from the
        // presets, then saved, as on the phone.
        const saved = val == null ? '' : String(val);
        const area = el('textarea', {
          rows: '4',
          maxlength: c.maxLength != null ? String(c.maxLength) : null,
          placeholder: field.placeholder || '',
          disabled: isDisabled,
          'aria-label': field.label || key,
        });
        area.value = saved;
        const chips = (field.presets || []).map(pr => {
          const chip = el('button', {type: 'button', class: 'chip' + (pr.value === '' ? ' mute' : ''), disabled: isDisabled, onclick: () => { area.value = pr.value; sync(); area.focus(); }}, pr.label);
          chip.dataset.v = pr.value;
          return chip;
        });
        const saveBtn = btn('Save', async () => {
          const next = area.value.trim();
          if (!await maybeConfirm(next)) return;
          saveBtn.disabled = true;
          const ok = await onChange(key, next, field);
          if (ok === false) sync();
        }, 'primary');
        const sync = () => {
          const t = area.value.trim();
          saveBtn.disabled = isDisabled || t === saved.trim();
          for (const ch of chips) ch.classList.toggle('on', ch.dataset.v !== '' && ch.dataset.v === t);
        };
        area.addEventListener('input', sync);
        sync();
        ctl = el('div', {class: 'mf-long'}, area,
          chips.length ? el('div', {class: 'mf-presets'}, chips) : null,
          el('div', {class: 'btns'}, saveBtn));
      } else {
        const input = el('input', {
          type: 'text',
          value: val == null ? '' : String(val),
          placeholder: field.placeholder || '',
          maxlength: c.maxLength != null ? String(c.maxLength) : null,
          disabled: isDisabled,
          style: 'min-width:180px',
          'aria-label': field.label || key,
        });
        input.addEventListener('change', async () => {
          const next = input.value;
          if (c.pattern && !new RegExp(c.pattern).test(next)) {
            notify(c.patternError || 'Invalid value', {kind: 'problem'});
            input.value = val == null ? '' : String(val);
            return;
          }
          if (!await maybeConfirm(next)) { input.value = val == null ? '' : String(val); return; }
          const ok = await onChange(key, next, field);
          if (ok === false) input.value = val == null ? '' : String(val);
        });
        ctl = input;
      }

      // "Changed" view: put a row back to what a fresh install has.
      if (showReset && 'default' in field && !isDisabled && type !== 'secret' && type !== 'action' && val != null && String(val) !== String(field.default)) {
        const shownDefault = (field.options || []).find(o => typeof o === 'object' && String(o.value) === String(field.default));
        const reset = btn('Reset', async () => { reset.disabled = true; if (await onChange(key, field.default, field) === false) reset.disabled = false; }, 'ghost');
        reset.title = 'Back to the default: ' + (shownDefault ? shownDefault.label : field.default === '' ? '(empty)' : String(field.default));
        ctl = el('div', {class: 'row', style: 'gap:8px'}, reset, ctl);
      }
      const wide = ctl && ctl.classList && ctl.classList.contains('mf-long');
      into.append(el('div', {class: 'opt mf-row' + (isPhoneOnly ? ' mf-phone-only' : '') + (wide ? ' mf-wide' : '') + (field.under ? ' mf-under' : ''), id: rowIds ? 'set-' + key : null, 'data-key': key}, meta, el('div', {class: 'mf-ctl'}, ctl)));
    };
    for (const field of (sec.fields || [])) {
      if (!field.rows) { draw(field, card); continue; }
      // Switches that belong together: one row that opens, with how many are on.
      const body = el('div', {class: 'fr-body'}), count = el('div', {class: 'end'});
      for (const f of field.rows) draw(f, body);
      // A search shows only some of them: no count then.
      const say = () => { count.textContent = terms.length ? '' : body.querySelectorAll('input:checked').length + ' of ' + field.rows.length; };
      body.addEventListener('change', say);
      say();
      const isOpen = openFolds.has(field.key) || terms.length > 0;
      const fold = el('details', {class: 'fr' + (isOpen ? ' was-open' : ''), open: isOpen},
        el('summary', {}, el('div', {class: 'thumb acc'}, icon(field.icon)), el('div', {class: 't'}, el('b', {}, hl(field.label, terms))), count), body);
      fold.addEventListener('toggle', () => {
        if (!fold.isConnected) return;
        fold.classList.remove('was-open');
        if (!terms.length) fold.open ? openFolds.add(field.key) : openFolds.delete(field.key);
      });
      card.append(fold);
    }
    if (sec.footer) card.append(sec.footer);
    sect.append(card);
    wrap.append(sect);
  }
  return wrap;
}
''';
