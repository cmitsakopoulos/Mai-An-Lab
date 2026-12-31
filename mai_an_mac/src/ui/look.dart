/// How the page looks (`/js/look.js`): the theme, kept in this browser, and
/// the settings that are the same on every device of the household (5.3):
/// accent colour, library sort and default quality (`s.shared`).
const uiLookJs = r'''
import {app} from '/js/state.js';
import {post} from '/js/core.js';

const keep = (k, v) => { try { if (v == null) localStorage.removeItem(k); else localStorage.setItem(k, v); } catch (_) {} };
const kept = k => { try { return localStorage.getItem(k); } catch (_) { return null; } };

// ── Theme: Auto (follow the computer), Light or Dark ──
const THEME_KEY = 'maian.theme';
export const themeNow = () => { const t = kept(THEME_KEY); return t === 'light' || t === 'dark' ? t : 'auto'; };
export function applyTheme(t = themeNow()) {
  if (t === 'auto') document.documentElement.removeAttribute('data-theme'); else document.documentElement.dataset.theme = t;
  const seg = document.getElementById('themeSeg');
  if (seg) for (const b of seg.children) { b.classList.toggle('on', b.dataset.t === t); b.setAttribute('aria-pressed', String(b.dataset.t === t)); }
}
export function setTheme(t) { keep(THEME_KEY, t === 'auto' ? null : t); applyTheme(t); }

// ── Accent: as the phone does it, made legible on black and on white ──
export const ACCENT = '#FFD60A';
const ACCENT_KEY = 'maian.accent';
const rgb = hex => [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16));
const toHex = c => '#' + c.map(v => Math.round(v).toString(16).padStart(2, '0')).join('');
const light = c => { const [r, g, b] = c.map(v => { v /= 255; return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
/// [c] moved towards [to] until its lightness is right.
function until(c, to, ok) {
  for (let k = 0; k <= 1; k += 0.04) { const x = c.map((v, i) => v + (to - v) * k); if (ok(light(x))) return x; }
  return c;
}
const ink = c => { const l = light(c); return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05) ? '#121212' : '#ffffff'; };
let drawn = '';
export function applyAccent(hex) {
  if (!/^#[0-9a-f]{6}$/i.test(hex || '')) hex = ACCENT;
  hex = hex.toUpperCase();
  if (hex === drawn) return;
  drawn = hex;
  const css = document.documentElement.style;
  const names = ['--acc-d', '--acc-d-ink', '--acc-l', '--acc-l-ink'];
  // The yellow is in the style sheet, for both themes.
  if (hex === ACCENT) { names.forEach(n => css.removeProperty(n)); keep(ACCENT_KEY, null); return; }
  const c = rgb(hex), d = until(c, 255, l => l >= 0.13), l = until(c, 0, x => x <= 0.42);
  [toHex(d), ink(d), toHex(l), ink(l)].forEach((v, i) => css.setProperty(names[i], v));
  keep(ACCENT_KEY, hex);
}

/// Called with every state.
export function applyShared(s) { if (s.shared) applyAccent(s.shared.accent); }

/// Chooses [value] for every device. False when it was refused.
export async function share(key, value) {
  const r = await post('/api/settings/share', {key, value});
  if (!r._ok) return false;
  if (app.S) app.S.shared = r.shared;
  applyShared(r);
  return true;
}

applyTheme();
applyAccent(kept(ACCENT_KEY));
''';
