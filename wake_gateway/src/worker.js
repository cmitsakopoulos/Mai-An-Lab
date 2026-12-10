// Mai An's wake gateway (PLAN_5.1_NETWORK.md, N3; Q5 decided: a tiny
// gateway). A Cloudflare Worker that holds the Firebase key so the app
// never does, and sends one thing: a high-priority, empty "wake up" to a
// phone.
//
// It keeps nothing. A phone registers its Firebase token and gets back a
// *wake ticket*: the token sealed with this gateway's key (AES-GCM). The
// phone gives the ticket to its household's computers only (over the
// paired link). Holding a ticket is what lets a computer wake that phone;
// the gateway can open it, nobody else can, and it says nothing about the
// phone, its owner or its music. A wake carries no data but "w": the phone
// asks its computers over iroh what they want.
//
// Routes:
//   GET  /config    the Firebase client options the app starts with
//                   (public: they are in every Firebase app).
//   POST /register  {token}            -> {ticket}
//   POST /wake      {ticket}           -> {ok: true} | {gone: true} (410)
//
// Secrets (wrangler secret put): FCM_SERVICE_ACCOUNT (the service
// account's JSON), TICKET_KEY (32 random bytes, base64). Vars:
// FIREBASE_CONFIG (JSON: apiKey, appId, projectId, messagingSenderId).

const enc = new TextEncoder();
const dec = new TextDecoder();

/// One wake per ticket in this long (a computer also waits 60 s itself).
export const WAKE_GAP_MS = 20_000;

function b64url(bytes) {
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function unb64(s) {
  const t = s.replace(/-/g, '+').replace(/_/g, '/');
  const bin = atob(t + '='.repeat((4 - (t.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

const json = (body, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });

async function ticketKey(env) {
  const raw = unb64(env.TICKET_KEY.trim());
  if (raw.length !== 32) throw new Error('TICKET_KEY must be 32 bytes');
  return crypto.subtle.importKey('raw', raw, 'AES-GCM', false, [
    'encrypt',
    'decrypt',
  ]);
}

/// "1." + base64url(iv ‖ sealed token).
export async function seal(env, token) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData: enc.encode('maian-wake-1') },
      await ticketKey(env),
      enc.encode(token),
    ),
  );
  const all = new Uint8Array(12 + ct.length);
  all.set(iv);
  all.set(ct, 12);
  return '1.' + b64url(all);
}

/// The token in [ticket], or null when it isn't one of ours.
export async function open(env, ticket) {
  if (typeof ticket !== 'string' || !ticket.startsWith('1.')) return null;
  try {
    const all = unb64(ticket.slice(2));
    if (all.length < 12 + 16 + 1) return null;
    const pt = await crypto.subtle.decrypt(
      {
        name: 'AES-GCM',
        iv: all.slice(0, 12),
        additionalData: enc.encode('maian-wake-1'),
      },
      await ticketKey(env),
      all.slice(12),
    );
    return dec.decode(pt);
  } catch {
    return null;
  }
}

// ── Firebase (HTTP v1): an OAuth token from the service account ──────────

let cachedAccess = null; // {token, until}

function pemToDer(pem) {
  const body = pem
    .replace(/-----BEGIN [^-]+-----/, '')
    .replace(/-----END [^-]+-----/, '')
    .replace(/\s+/g, '');
  return unb64(body);
}

async function accessToken(env, fetcher, now) {
  if (cachedAccess && cachedAccess.until > now + 60_000) {
    return cachedAccess.token;
  }
  const sa = JSON.parse(env.FCM_SERVICE_ACCOUNT);
  const iat = Math.floor(now / 1000);
  const header = b64url(enc.encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' })));
  const claims = b64url(
    enc.encode(
      JSON.stringify({
        iss: sa.client_email,
        scope: 'https://www.googleapis.com/auth/firebase.messaging',
        aud: 'https://oauth2.googleapis.com/token',
        iat,
        exp: iat + 3600,
      }),
    ),
  );
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(sa.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = new Uint8Array(
    await crypto.subtle.sign(
      'RSASSA-PKCS1-v1_5',
      key,
      enc.encode(`${header}.${claims}`),
    ),
  );
  const r = await fetcher('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body:
      'grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer' +
      `&assertion=${header}.${claims}.${b64url(sig)}`,
  });
  if (!r.ok) throw new Error(`OAuth ${r.status}`);
  const j = await r.json();
  cachedAccess = { token: j.access_token, until: now + (j.expires_in ?? 3600) * 1000 };
  return cachedAccess.token;
}

/// Sends the wake. 'ok', 'gone' (the token is dead: the app was removed or
/// its data cleared) or throws.
async function sendWake(env, token, fetcher, now) {
  const sa = JSON.parse(env.FCM_SERVICE_ACCOUNT);
  const access = await accessToken(env, fetcher, now);
  const r = await fetcher(
    `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
    {
      method: 'POST',
      headers: {
        authorization: `Bearer ${access}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        message: {
          token,
          data: { w: '1' },
          android: { priority: 'HIGH', ttl: '60s' },
        },
      }),
    },
  );
  if (r.ok) return 'ok';
  if (r.status === 404 || r.status === 400) {
    const t = await r.text();
    if (r.status === 404 || t.includes('UNREGISTERED') || t.includes('INVALID_ARGUMENT')) {
      return 'gone';
    }
  }
  if (r.status === 401) cachedAccess = null;
  throw new Error(`FCM ${r.status}`);
}

// ── the routes ───────────────────────────────────────────────────────────

const lastWake = new Map(); // ticket hash -> ms (per isolate; best effort)

async function hashOf(s) {
  return b64url(
    new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(s))),
  ).slice(0, 22);
}

export async function handle(request, env, { fetcher = fetch, now = Date.now } = {}) {
  const url = new URL(request.url);
  const route = `${request.method} ${url.pathname}`;
  try {
    if (route === 'GET /config') {
      return json(JSON.parse(env.FIREBASE_CONFIG));
    }
    if (route === 'POST /register') {
      const body = await request.json().catch(() => null);
      const token = body?.token;
      if (typeof token !== 'string' || token.length < 20 || token.length > 4096) {
        return json({ error: 'token' }, 400);
      }
      return json({ ticket: await seal(env, token) });
    }
    if (route === 'POST /wake') {
      const body = await request.json().catch(() => null);
      const token = await open(env, body?.ticket);
      if (token == null) return json({ error: 'ticket' }, 400);
      const h = await hashOf(body.ticket);
      const t = now();
      const was = lastWake.get(h);
      if (was != null && t - was < WAKE_GAP_MS) {
        return json({ ok: true, waking: true });
      }
      lastWake.set(h, t);
      if (lastWake.size > 10_000) lastWake.clear();
      const r = await sendWake(env, token, fetcher, t);
      if (r === 'gone') {
        lastWake.delete(h);
        return json({ gone: true }, 410);
      }
      return json({ ok: true });
    }
    return json({ error: 'not found' }, 404);
  } catch (e) {
    return json({ error: String(e?.message ?? e) }, 502);
  }
}

export default {
  fetch: (request, env) => handle(request, env),
};

/// For the tests.
export function _reset() {
  cachedAccess = null;
  lastWake.clear();
}
