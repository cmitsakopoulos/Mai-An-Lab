/// Jarvis AI assistant (`/js/pages/assistant.js`, Phase B9); since 5.3
/// fixes H4 a chat in the Hub's Messages (#tgJarvis), no longer in Tools.
/// Streams replies, live tool-call steps, and conversation history from the
/// phone's `AssistantController` over RPC without ever exposing API keys.
const uiPageAssistantJs = r'''
import {app} from '/js/state.js';
import {$, el, fill, go, notify, phoneAway, icon} from '/js/core.js';
import {rpcCall, rpcCancel, rpcCan} from '/js/rpc.js';

const JARVIS = {
  state: null,
  live: null,
  sending: false,
  speakReply: false,
  subId: null,
  unsubEv: null,
  loading: false,
  lastSig: '',
  lastMsgCount: 0,
  reqSeq: 0,
};

const PROMPTS = [
  {label: 'Play something chill', q: 'play something chill'},
  {label: 'Play similar tracks', q: 'play similar'},
  {label: 'Library stats', q: 'how big is my library?'},
  {label: 'What can you do?', q: 'help'},
];

function isLinked(s) {
  return rpcCan(s, 'assistant.state');
}

export function initAssistant() {
  const form = $('jarvisForm');
  const input = $('jarvisInput');
  if (form && input) {
    form.addEventListener('submit', e => {
      e.preventDefault();
      sendMessage(input.value);
    });
    input.addEventListener('keydown', e => {
      if (e.key === 'Enter' && !e.shiftKey) {
        e.preventDefault();
        sendMessage(input.value);
      }
    });
    input.addEventListener('input', () => {
      input.style.height = 'auto';
      input.style.height = Math.min(input.scrollHeight, 140) + 'px';
    });
  }
  const clearBtn = $('jarvisClear');
  if (clearBtn) clearBtn.addEventListener('click', clearChat);
  const ttsBtn = $('jarvisTts');
  if (ttsBtn) ttsBtn.addEventListener('click', toggleTts);
  const speakChk = $('jarvisSpeakChk');
  if (speakChk) {
    speakChk.addEventListener('change', () => {
      JARVIS.speakReply = !!speakChk.checked;
    });
  }
  const cfgBtn = $('jarvisCfgBtn');
  if (cfgBtn) cfgBtn.addEventListener('click', () => go('settings/jarvis'));
}

export function leaveAssistant() {
  stopSub();
}

function stopSub() {
  if (JARVIS.unsubEv) {
    try { JARVIS.unsubEv(); } catch (_) {}
    JARVIS.unsubEv = null;
  }
  if (JARVIS.subId) {
    const id = JARVIS.subId;
    JARVIS.subId = null;
    rpcCancel(id).catch(() => {});
  }
}

export function renderAssistant(s) {
  const up = isLinked(s);
  const offline = $('jarvisOffline');
  const main = $('jarvisMain');
  if (!offline || !main) return;
  if (!up) {
    stopSub();
    offline.hidden = false;
    main.hidden = true;
    fill(offline, s && s.live && s.live.up
      ? el('div', {class: 'card empty-state'},
        el('b', null, 'Update the phone app to use Jarvis here'),
        el('p', {class: 'mute small'}, 'Jarvis runs on your phone against your local library and player, then streams replies here.'))
      : el('div', {class: 'card'}, phoneAway(s, 'Phone is not connected', 'Jarvis runs on your phone against your local library and player, then streams replies here.')));
    return;
  }
  offline.hidden = true;
  main.hidden = false;

  if (!JARVIS.subId && !JARVIS.loading) {
    startSub();
  }
  drawAssistant();
}

async function startSub() {
  JARVIS.loading = true;
  try {
    const res = await rpcCall('assistant.subscribe', {}, {timeoutMs: 10000});
    if (res && res.state) {
      JARVIS.state = res.state;
      if (!JARVIS.sending) JARVIS.live = res.state.live || null;
    }
    if (res && res.sub && app.events) {
      JARVIS.subId = res.sub;
      JARVIS.unsubEv = app.events.onRpcEvent(res.sub, ev => {
        if (ev && ev.type === 'state' && ev.state) {
          JARVIS.state = ev.state;
          if (!JARVIS.sending) JARVIS.live = ev.state.live || null;
          drawAssistant();
        }
      });
    }
    drawAssistant();
  } catch (e) {
    // Fallback to one-shot state fetch if subscribe failed.
    try {
      JARVIS.state = await rpcCall('assistant.state', {});
      drawAssistant();
    } catch (e2) {
      notify('Jarvis: ' + (e2.message || e2), {kind: 'problem'});
    }
  } finally {
    JARVIS.loading = false;
  }
}

async function sendMessage(raw) {
  const text = (raw || '').trim();
  if (!text || JARVIS.sending) return;
  const input = $('jarvisInput');
  if (input) {
    input.value = '';
    input.style.height = 'auto';
  }
  JARVIS.sending = true;
  JARVIS.live = {modelSteps: 0, draft: '', interim: '', awaitingModel: true, steps: []};
  if (JARVIS.state) {
    JARVIS.state = {
      ...JARVIS.state,
      thinking: true,
      messages: [...(JARVIS.state.messages || []), {sender: 'user', text}],
    };
  }
  drawAssistant(true);

  const callId = 'jarvis-' + Date.now() + '-' + (++JARVIS.reqSeq);
  const unsub = app.events ? app.events.onRpcEvent(callId, ev => {
    if (ev && ev.type === 'live' && ev.live) {
      JARVIS.live = ev.live;
      drawAssistant();
    }
  }) : null;

  try {
    const res = await rpcCall('assistant.send', {text, speak: JARVIS.speakReply}, {id: callId, timeoutMs: 120000});
    if (res) {
      JARVIS.state = res;
      JARVIS.live = res.live || null;
    }
  } catch (e) {
    notify('Jarvis: ' + (e.message || e), {kind: 'problem'});
    try {
      JARVIS.state = await rpcCall('assistant.state', {});
    } catch (_) {}
  } finally {
    if (unsub) unsub();
    JARVIS.sending = false;
    JARVIS.live = JARVIS.state ? (JARVIS.state.live || null) : null;
    drawAssistant(true);
    if (input) input.focus();
  }
}

async function clearChat() {
  if (JARVIS.sending) return;
  try {
    JARVIS.state = await rpcCall('assistant.clear', {});
    JARVIS.live = null;
    drawAssistant(true);
    notify('Conversation cleared');
  } catch (e) {
    notify('Clear failed: ' + (e.message || e), {kind: 'problem'});
  }
}

async function toggleTts() {
  const cur = !!(JARVIS.state && JARVIS.state.ttsEnabled);
  try {
    JARVIS.state = await rpcCall('assistant.set_tts', {enabled: !cur});
    drawAssistant();
    notify(!cur ? 'Phone voice replies on' : 'Phone voice replies muted');
  } catch (e) {
    notify('Voice toggle failed: ' + (e.message || e), {kind: 'problem'});
  }
}

function drawAssistant(forceScroll = false) {
  const st = JARVIS.state;
  const badge = $('jarvisBadge');
  const ttsBtn = $('jarvisTts');
  const clearBtn = $('jarvisClear');
  const sendBtn = $('jarvisSend');
  const input = $('jarvisInput');
  const thread = $('jarvisThread');
  if (!thread) return;

  const thinking = JARVIS.sending || !!(st && st.thinking);
  const msgs = (st && Array.isArray(st.messages)) ? st.messages : [];
  const live = JARVIS.live || (st && st.live) || null;

  if (badge) {
    if (!st) {
      badge.textContent = 'Connecting…';
      badge.className = 'pill';
    } else if (st.configured) {
      const prov = st.provider === 'ollama' ? 'Ollama' : 'Gemini';
      badge.textContent = prov + (st.model ? ' · ' + st.model : '');
      badge.className = 'pill ok';
    } else {
      badge.textContent = 'Local intents only';
      badge.className = 'pill warn';
    }
  }
  if (ttsBtn && st) {
    ttsBtn.textContent = st.ttsEnabled ? 'Phone voice: On' : 'Phone voice: Off';
    ttsBtn.className = st.ttsEnabled ? 'pill ok' : 'pill';
  }
  if (clearBtn) clearBtn.disabled = thinking || msgs.length === 0;
  if (sendBtn) sendBtn.disabled = thinking;
  if (input) input.placeholder = thinking ? 'Jarvis is thinking…' : 'Ask Jarvis to play, queue, search, or inspect your library…';

  // Skip DOM work if nothing visible changed.
  const sig = JSON.stringify({
    n: msgs.length,
    last: msgs.length ? msgs[msgs.length - 1].text : '',
    thinking,
    live,
    configured: !!(st && st.configured),
  });
  if (sig === JARVIS.lastSig && !forceScroll) return;
  const atBottom = (thread.scrollHeight - thread.scrollTop - thread.clientHeight) < 80;
  const grew = msgs.length !== JARVIS.lastMsgCount;
  JARVIS.lastSig = sig;
  JARVIS.lastMsgCount = msgs.length;

  const nodes = [];
  if (msgs.length === 0 && !thinking) {
    nodes.push(el('div', {class: 'jarvis-empty'},
      el('div', {class: 'jarvis-orb'}, icon('bot')),
      el('h3', null, 'Jarvis'),
      el('p', {class: 'mute small'}, st && st.configured
        ? 'Ask naturally — Jarvis controls playback, queues, stations, metadata, and search on your phone.'
        : 'Fast local commands work right away. Add a Gemini API key or Ollama endpoint in Settings → AI Assistant for full AI chat.'),
      el('div', {class: 'jarvis-prompts'},
        ...PROMPTS.map(p => el('button', {
          type: 'button',
          class: 'pill',
          onclick: () => sendMessage(p.q),
        }, p.label)),
      ),
    ));
  } else {
    for (const m of msgs) {
      nodes.push(renderBubble(m));
    }
    if (thinking) {
      nodes.push(renderLive(live));
    }
  }

  fill(thread, ...nodes);
  if (forceScroll || grew || atBottom) {
    thread.scrollTop = thread.scrollHeight;
  }
}

function renderBubble(m) {
  const isUser = m.sender === 'user';
  const body = el('div', {class: 'jarvis-text'});
  appendFormattedText(body, m.text || '');

  const extras = [];
  if (!isUser && Array.isArray(m.tools) && m.tools.length) {
    const okCount = m.tools.filter(t => t.ok !== false).length;
    const det = el('details', {class: 'jarvis-trail'},
      el('summary', null, `${m.tools.length} tool ${m.tools.length === 1 ? 'step' : 'steps'} (${okCount}/${m.tools.length} ok)`),
      el('ul', null, ...m.tools.map(t => el('li', {class: t.ok === false ? 'fail' : 'ok'},
        el('span', {class: 't-mark'}, t.ok === false ? '✕' : '✓'),
        el('span', null, t.label || t.name || 'Tool'),
        t.summary ? el('span', {class: 'mute small'}, ' — ' + t.summary) : null,
      ))),
    );
    extras.push(det);
  }
  if (!isUser && Array.isArray(m.options) && m.options.length) {
    extras.push(el('div', {class: 'jarvis-opts'},
      ...m.options.map(o => el('button', {
        type: 'button',
        class: 'pill',
        onclick: () => sendMessage(o.id || o.label),
      }, o.label + (o.subtitle ? ' · ' + o.subtitle : ''))),
    ));
  }

  const actions = !isUser ? el('div', {class: 'jarvis-acts'},
    el('button', {
      type: 'button',
      class: 'ghost small',
      onclick: async () => {
        try {
          await navigator.clipboard.writeText(m.text || '');
          notify('Copied reply');
        } catch (_) {}
      },
    }, 'Copy'),
  ) : null;

  return el('div', {class: 'jarvis-row ' + (isUser ? 'user' : 'bot')},
    el('div', {class: 'jarvis-bubble'}, ...extras, body, actions),
  );
}

function renderLive(live) {
  const items = [];
  if (live && live.interim) {
    items.push(el('div', {class: 'small mute', style: 'margin-bottom:6px'}, live.interim));
  }
  if (live && Array.isArray(live.steps) && live.steps.length) {
    items.push(el('ul', {class: 'jarvis-live-steps'},
      ...live.steps.map(s => {
        const mark = s.state === 'done' ? '✓' : s.state === 'failed' ? '✕' : '◌';
        return el('li', {class: s.state || 'running'},
          el('span', {class: 't-mark'}, mark),
          el('span', null, s.label || s.name || 'Working…'),
          s.summary ? el('span', {class: 'mute small'}, ' — ' + s.summary) : null,
        );
      }),
    ));
  }
  if (live && live.draft) {
    const body = el('div', {class: 'jarvis-text streaming'});
    appendFormattedText(body, live.draft);
    items.push(body);
  } else if (!live || !live.steps || !live.steps.length) {
    items.push(el('div', {class: 'mute small'}, 'Thinking…'));
  }
  return el('div', {class: 'jarvis-row bot'},
    el('div', {class: 'jarvis-bubble live'}, ...items),
  );
}

/// Safe DOM-only renderer for lightweight markdown (paragraphs, bullets,
/// bold, inline code, and https links) without ever touching innerHTML.
function appendFormattedText(container, text) {
  const lines = String(text || '').replace(/\r\n/g, '\n').split('\n');
  let ul = null;
  for (const line of lines) {
    const trimmed = line.trim();
    if (/^[-*•]\s+/.test(trimmed)) {
      if (!ul) {
        ul = el('ul', {class: 'jarvis-md-list'});
        container.appendChild(ul);
      }
      const li = el('li');
      appendInline(li, trimmed.replace(/^[-*•]\s+/, ''));
      ul.appendChild(li);
      continue;
    }
    ul = null;
    if (!trimmed) {
      container.appendChild(el('div', {class: 'jarvis-gap'}));
      continue;
    }
    const p = el('p');
    appendInline(p, line);
    container.appendChild(p);
  }
}

function appendInline(parent, text) {
  const re = /(\*\*[^*]+\*\*|`[^`]+`|\[[^\]]+\]\(https?:\/\/[^)\s]+\))/g;
  let last = 0;
  let m;
  while ((m = re.exec(text)) !== null) {
    if (m.index > last) parent.appendChild(document.createTextNode(text.slice(last, m.index)));
    const tok = m[0];
    if (tok.startsWith('**') && tok.endsWith('**')) {
      parent.appendChild(el('strong', null, tok.slice(2, -2)));
    } else if (tok.startsWith('`') && tok.endsWith('`')) {
      parent.appendChild(el('code', null, tok.slice(1, -1)));
    } else {
      const lm = /^\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)$/.exec(tok);
      if (lm) {
        parent.appendChild(el('a', {href: lm[2], target: '_blank', rel: 'noopener noreferrer'}, lm[1]));
      } else {
        parent.appendChild(document.createTextNode(tok));
      }
    }
    last = m.index + tok.length;
  }
  if (last < text.length) parent.appendChild(document.createTextNode(text.slice(last)));
}
''';
