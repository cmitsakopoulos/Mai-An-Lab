/// Live-link RPC client, SSE event stream, and phone-sourced confirmation copy (`/js/rpc.js`).
const uiRpcJs = r'''
import {app} from '/js/state.js';

const H = {'x-maian': '1'};

export class RpcError extends Error {
  constructor(code, message, {details = null, status = 500} = {}) {
    super(message || 'RPC failed');
    this.name = 'RpcError';
    this.code = code || 'internal';
    this.details = details;
    this.status = status;
  }
}

/// Whether the live phone advertises [method] at version >= [minVersion].
export function rpcCan(state, method, minVersion = 1) {
  const s = state || app.S;
  const can = s && s.live && s.live.up && s.live.can;
  return !!(can && typeof can[method] === 'number' && can[method] >= minVersion);
}

/// Invoke an RPC method on the live phone through `/api/rpc/call`.
/// Resolves with `data` on success or throws [RpcError].
export async function rpcCall(method, params = {}, {timeoutMs = 15000, id = null, device = null} = {}) {
  const body = {method, params, timeout_ms: timeoutMs};
  if (id) body.id = id;
  if (device) body.device = device;
  const r = await fetch('/api/rpc/call', {
    method: 'POST',
    headers: {...H, 'content-type': 'application/json'},
    body: JSON.stringify(body),
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.ok) {
    throw new RpcError(j.code || (r.status === 503 ? 'offline' : 'internal'), j.error || ('HTTP ' + r.status), {
      details: j.details ?? null,
      status: r.status,
    });
  }
  return j.data;
}

/// Cancel an in-flight RPC call or long-lived subscription on the phone.
export async function rpcCancel(id, {device = null} = {}) {
  if (!id) return false;
  const body = {id};
  if (device) body.device = device;
  const r = await fetch('/api/rpc/cancel', {
    method: 'POST',
    headers: {...H, 'content-type': 'application/json'},
    body: JSON.stringify(body),
  });
  const j = await r.json().catch(() => ({}));
  return !!(r.ok && j.sent);
}

/// URL for fetching a large RPC payload staged by the phone.
export function rpcBlobUrl(handle) {
  return '/api/rpc/blob?handle=' + encodeURIComponent(handle);
}

/// Stage a binary payload on the Mac and get `{handle, bytes, content_type}`.
export async function uploadRpcBlob(body, contentType = 'application/octet-stream') {
  const r = await fetch('/api/rpc/blob', {
    method: 'POST',
    headers: {...H, 'content-type': contentType},
    body,
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.ok) throw new RpcError('internal', j.error || ('Upload failed (HTTP ' + r.status + ')'), {status: r.status});
  return j;
}

/// Multiplexed SSE event stream (`/api/events`): carries state snapshots on
/// `message` and streamed RPC `event {sub, data}` frames on `event: rpc`.
export function createEventStream({onState, onDisconnect, onPlayer, reconnectMs = 2000} = {}) {
  let es = null;
  let stopped = false;
  let retryTimer = null;
  const bySub = new Map();
  const anyListeners = new Set();

  function dispatchRpc(ev) {
    let payload;
    try { payload = JSON.parse(ev.data); } catch (_) { return; }
    for (const fn of anyListeners) {
      try { fn(payload); } catch (_) {}
    }
    const listeners = payload && payload.sub ? bySub.get(payload.sub) : null;
    if (listeners) {
      for (const fn of [...listeners]) {
        try { fn(payload.data, payload); } catch (_) {}
      }
    }
  }

  function open() {
    if (stopped) return;
    es = new EventSource('/api/events');
    es.onmessage = e => {
      try {
        const s = JSON.parse(e.data);
        if (onState) onState(s);
      } catch (_) {}
    };
    es.addEventListener('rpc', dispatchRpc);
    // The phone's commands for this computer's player (5.0 D2.9).
    es.addEventListener('player', e => {
      let cmd;
      try { cmd = JSON.parse(e.data); } catch (_) { return; }
      if (onPlayer) Promise.resolve(onPlayer(cmd)).catch(() => {});
    });
    es.onerror = () => {
      if (es) { es.close(); es = null; }
      if (onDisconnect) onDisconnect();
      if (!stopped) retryTimer = setTimeout(open, reconnectMs);
    };
  }

  return {
    start() {
      stopped = false;
      open();
    },
    stop() {
      stopped = true;
      clearTimeout(retryTimer);
      if (es) { es.close(); es = null; }
    },
    onRpcEvent(sub, fn) {
      let set = bySub.get(sub);
      if (!set) { set = new Set(); bySub.set(sub, set); }
      set.add(fn);
      return () => {
        set.delete(fn);
        if (!set.size) bySub.delete(sub);
      };
    },
    onAnyRpcEvent(fn) {
      anyListeners.add(fn);
      return () => anyListeners.delete(fn);
    },
  };
}

// Phone-sourced confirmation texts (`ui.confirms`), cached per live session.
let confirmCache = null;
let confirmPromise = null;

export function clearConfirmCache() {
  confirmCache = null;
  confirmPromise = null;
}

export async function getConfirmSpec(key) {
  if (!rpcCan(app.S, 'ui.confirms')) return null;
  if (!confirmCache) {
    if (!confirmPromise) {
      confirmPromise = rpcCall('ui.confirms', {}, {timeoutMs: 4000})
        .then(d => {
          confirmCache = (d && d.confirms && typeof d.confirms === 'object') ? d.confirms : {};
          return confirmCache;
        })
        .catch(() => null)
        .finally(() => { confirmPromise = null; });
    }
    const loaded = await confirmPromise;
    if (!loaded) return null;
  }
  return (confirmCache && confirmCache[key]) || null;
}

export function formatConfirm(spec, vars = {}) {
  const sub = s => String(s || '').replace(/\{(\w+)\}/g, (_, k) => vars[k] != null ? String(vars[k]) : '{' + k + '}');
  return {
    title: sub(spec.title),
    message: sub(spec.message),
    confirm: sub(spec.confirm || 'Confirm'),
    cancel: sub(spec.cancel || 'Cancel'),
    danger: !!spec.danger,
  };
}
''';
