// node --test wake_gateway/test: the gateway with Google faked.
import assert from 'node:assert/strict';
import { generateKeyPairSync, randomBytes } from 'node:crypto';
import { beforeEach, test } from 'node:test';

import { WAKE_GAP_MS, _reset, handle, open, seal } from '../src/worker.js';

const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const env = {
  TICKET_KEY: randomBytes(32).toString('base64'),
  FCM_SERVICE_ACCOUNT: JSON.stringify({
    project_id: 'mai-an-test',
    client_email: 'wake@mai-an-test.iam.gserviceaccount.com',
    private_key: privateKey.export({ type: 'pkcs8', format: 'pem' }),
  }),
  FIREBASE_CONFIG: JSON.stringify({
    apiKey: 'k',
    appId: '1:2:android:3',
    projectId: 'mai-an-test',
    messagingSenderId: '2',
  }),
};

const TOKEN = 'fcm-token-' + 'x'.repeat(140);
let sent, clock, fcmStatus;

function fakeGoogle(url, init) {
  if (url.startsWith('https://oauth2.googleapis.com/')) {
    assert.match(init.body, /assertion=[\w-]+\.[\w-]+\.[\w-]+$/);
    return Promise.resolve(Response.json({ access_token: 'at', expires_in: 3600 }));
  }
  assert.equal(url, 'https://fcm.googleapis.com/v1/projects/mai-an-test/messages:send');
  assert.equal(init.headers.authorization, 'Bearer at');
  sent.push(JSON.parse(init.body).message);
  return Promise.resolve(
    fcmStatus === 200
      ? Response.json({ name: 'm' })
      : new Response('{"error":{"status":"NOT_FOUND","details":[{"errorCode":"UNREGISTERED"}]}}', {
          status: fcmStatus,
        }),
  );
}

const call = (method, path, body) =>
  handle(
    new Request(`https://wake.example${path}`, {
      method,
      body: body == null ? undefined : JSON.stringify(body),
    }),
    env,
    { fetcher: fakeGoogle, now: () => clock },
  );

beforeEach(() => {
  _reset();
  sent = [];
  clock = 1_000_000;
  fcmStatus = 200;
});

test('a ticket opens to its token here only, and says nothing', async () => {
  const t = await seal(env, TOKEN);
  assert.ok(!t.includes('fcm-token'));
  assert.equal(await open(env, t), TOKEN);
  const other = { ...env, TICKET_KEY: randomBytes(32).toString('base64') };
  assert.equal(await open(other, t), null);
  assert.equal(await open(env, t.slice(0, -2) + 'AA'), null);
  assert.equal(await open(env, 'nonsense'), null);
  // Sealed twice, two different tickets.
  assert.notEqual(await seal(env, TOKEN), t);
});

test('config, register, wake: an empty high-priority message', async () => {
  assert.equal((await (await call('GET', '/config')).json()).projectId, 'mai-an-test');
  const { ticket } = await (await call('POST', '/register', { token: TOKEN })).json();
  const r = await call('POST', '/wake', { ticket });
  assert.equal(r.status, 200);
  assert.deepEqual(sent, [
    { token: TOKEN, data: { w: '1' }, android: { priority: 'HIGH', ttl: '60s' } },
  ]);
});

test('one wake per ticket per gap; then again', async () => {
  const { ticket } = await (await call('POST', '/register', { token: TOKEN })).json();
  await call('POST', '/wake', { ticket });
  const again = await (await call('POST', '/wake', { ticket })).json();
  assert.deepEqual(again, { ok: true, waking: true });
  assert.equal(sent.length, 1);
  clock += WAKE_GAP_MS;
  await call('POST', '/wake', { ticket });
  assert.equal(sent.length, 2);
});

test('a dead token says gone; a bad ticket or token is refused', async () => {
  const { ticket } = await (await call('POST', '/register', { token: TOKEN })).json();
  fcmStatus = 404;
  const r = await call('POST', '/wake', { ticket });
  assert.equal(r.status, 410);
  assert.deepEqual(await r.json(), { gone: true });
  assert.equal((await call('POST', '/wake', { ticket: '1.AAAA' })).status, 400);
  assert.equal((await call('POST', '/register', { token: 'short' })).status, 400);
  assert.equal((await call('GET', '/nothing')).status, 404);
});
