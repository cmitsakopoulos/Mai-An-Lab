/// Settings → Other apps (`/js/mcp.js`, 4.1 step 3.1): lets an MCP client
/// on this Mac (Claude Desktop, Claude Code…) use the library, shows how to
/// connect one, and who used it lately.
const uiMcpJs = r'''
import {$, el, fill, badge, btn, post, get, notify, agoMs, copyText, sw} from '/js/core.js';
import {confirmPrompt} from '/js/components.js';

let rev = null, info = null, loading = false;

/// Called with every state: fetches again when access or use changed.
export function renderMcp(s) {
  const m = s.mcp || {on: false, rev: 0};
  const key = m.on + ':' + m.rev;
  if (key !== rev && !loading) load(key);
}

async function load(key) {
  loading = true;
  try { info = await get('/api/mcp'); rev = key; } catch (_) { /* next state tries again */ } finally { loading = false; draw(); }
}

const q = s => /[\s"'\\$`]/.test(s) ? '"' + s.replace(/(["\\$`])/g, '\\$1') + '"' : s;

function snippet(title, text, note) {
  return el('div', {class: 'mcp-snip'},
    el('div', {class: 'row', style: 'gap:8px'}, el('b', {class: 'small'}, title), el('span', {class: 'grow'}),
      btn('Copy', () => copyText(text, 'Copied'), 'ghost small', 'copy')),
    el('pre', {class: 'mono tiny'}, text),
    note ? el('div', {class: 'tiny mute'}, note) : null);
}

function draw() {
  if (!info) return;
  sw('mcpOn', info.on);
  fill('mcpRight', info.on ? badge('On', 'ok') : badge('Off'));
  if (!info.on) { fill('mcpBody'); return; }
  const cmd = [info.command, ...info.args];
  const desktop = '{\n  "mcpServers": {\n    "mai-an": {\n      "command": ' + JSON.stringify(info.command) + ',\n      "args": ' + JSON.stringify(info.args).replace(/","/g, '", "') + '\n    }\n  }\n}';
  const used = (info.clients || []).sort((a, b) => b.at - a.at);
  fill('mcpBody',
    snippet('Claude Code', 'claude mcp add mai-an -- ' + cmd.map(q).join(' '), 'Run it once in a terminal.'),
    snippet('Claude Desktop', desktop, 'Add it to claude_desktop_config.json (Settings → Developer → Edit Config), then restart Claude.'),
    snippet('Other clients over HTTP', info.url + '\nAuthorization: Bearer <the key in ' + info.keyFile + '>', 'Turning this off and on makes a new key.'),
    used.length ? el('div', {class: 'mcp-used'}, el('b', {class: 'small'}, 'Used lately'),
      ...used.map(u => el('div', {class: 'tiny mute'}, u.name + ' · ' + agoMs(u.at) + ' · ' + u.calls + (u.calls === 1 ? ' request' : ' requests') +
        (u.writes ? ' · ' + u.writes + (u.writes === 1 ? ' change' : ' changes') : '')))) : null);
}

async function toggle(e) {
  const on = e.target.checked;
  if (on) {
    const ok = await confirmPrompt({
      title: 'Let other apps use your library?',
      message: 'Apps on this computer that you connect (Claude Desktop, Claude Code, any MCP client) can search your songs, read their files, plays and history, and fix their details. A song this computer holds is changed one at a time and can be undone; anything else waits for you in Library → To review. Nothing reaches the internet through this.',
      confirm: 'Turn on',
    });
    if (!ok) { e.target.checked = false; return; }
  }
  const r = await post('/api/mcp', {on});
  if (!r._ok) { e.target.checked = !on; return; }
  info = r; draw();
  notify(on ? 'Other apps can use your library' : 'Other apps can\'t use your library now');
}

export function initMcp() {
  $('mcpOn').addEventListener('change', toggle);
}
''';
