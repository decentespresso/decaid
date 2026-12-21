import { test, beforeEach, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import worker from '../src/index.js';

const ORIGIN = 'https://relay.example.workers.dev';
const PICKER_URI = 'https://photospicker.google.com/session/abc123';
const CLIENT_SECRET = 'test-client-secret-value';

class MemoryKV {
  constructor() {
    this.store = new Map();
    this.puts = [];
  }
  async get(key) {
    return this.store.has(key) ? this.store.get(key) : null;
  }
  async put(key, value, options = {}) {
    this.store.set(key, value);
    this.puts.push({ key, value: JSON.parse(value), options });
  }
  async delete(key) {
    this.store.delete(key);
  }
}

let env;
let fetchCalls;
let fetchHandler;
const realFetch = globalThis.fetch;

beforeEach(() => {
  env = {
    SESSIONS: new MemoryKV(),
    GOOGLE_CLIENT_ID: 'test-client-id.apps.googleusercontent.com',
    GOOGLE_CLIENT_SECRET: CLIENT_SECRET,
  };
  fetchCalls = [];
  fetchHandler = () => {
    throw new Error('Unexpected upstream fetch');
  };
  globalThis.fetch = async (input, init = {}) => {
    const call = { url: String(input), init };
    fetchCalls.push(call);
    return fetchHandler(call);
  };
});

afterEach(() => {
  globalThis.fetch = realFetch;
});

function jsonResponse(status, body) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function call(method, path, body) {
  const init = { method };
  if (body !== undefined) {
    init.body = typeof body === 'string' ? body : JSON.stringify(body);
    init.headers = { 'Content-Type': 'application/json' };
  }
  return worker.fetch(new Request(`${ORIGIN}${path}`, init), env);
}

function assertNoStore(response) {
  assert.equal(response.headers.get('Cache-Control'), 'no-store');
}

function googleHappyPath({ url, init }) {
  if (url === 'https://oauth2.googleapis.com/token') {
    const form = new URLSearchParams(init.body);
    if (form.get('grant_type') === 'authorization_code') {
      return jsonResponse(200, {
        access_token: 'access-1',
        refresh_token: 'refresh-1',
        expires_in: 3599,
        token_type: 'Bearer',
      });
    }
    if (form.get('grant_type') === 'refresh_token') {
      return jsonResponse(200, { access_token: 'access-2', expires_in: 3599 });
    }
  }
  if (url === 'https://photospicker.googleapis.com/v1/sessions') {
    return jsonResponse(200, { id: 'picker-session-1', pickerUri: PICKER_URI, mediaItemsSet: false });
  }
  throw new Error(`Unexpected upstream fetch ${url}`);
}

async function createSession() {
  const response = await call('POST', '/session');
  assert.equal(response.status, 200);
  return response.json();
}

test('GET /health reports configuration state', async () => {
  let response = await call('GET', '/health');
  assert.equal(response.status, 200);
  assertNoStore(response);
  assert.deepEqual(await response.json(), { ok: true, configured: true });

  delete env.GOOGLE_CLIENT_SECRET;
  response = await call('GET', '/health');
  assert.deepEqual(await response.json(), { ok: true, configured: false });
});

test('full happy path: session, start, callback, single-use claim, refresh', async () => {
  fetchHandler = googleHappyPath;

  const sessionResponse = await call('POST', '/session');
  assert.equal(sessionResponse.status, 200);
  assertNoStore(sessionResponse);
  const session = await sessionResponse.json();
  assert.match(session.sessionId, /^[0-9a-f]{64}$/);
  assert.match(session.claimSecret, /^[0-9a-f]{64}$/);
  assert.equal(session.qrUrl, `${ORIGIN}/start?s=${session.sessionId}`);
  assert.equal(session.pollIntervalSeconds, 2);
  assert.equal(session.expiresInSeconds, 600);

  const stored = env.SESSIONS.puts.at(-1);
  assert.equal(stored.options.expirationTtl, 600);
  assert.equal(stored.value.status, 'pending');
  assert.match(stored.value.claimSecretHash, /^[0-9a-f]{64}$/);
  assert.notEqual(stored.value.claimSecretHash, session.claimSecret);
  assert.equal(JSON.stringify(stored.value).includes(session.claimSecret), false);

  const pending = await call('POST', '/claim', {
    sessionId: session.sessionId,
    claimSecret: session.claimSecret,
  });
  assert.equal(pending.status, 202);
  assertNoStore(pending);
  assert.deepEqual(await pending.json(), { status: 'pending' });

  const start = await call('GET', `/start?s=${session.sessionId}`);
  assert.equal(start.status, 302);
  assertNoStore(start);
  const auth = new URL(start.headers.get('Location'));
  assert.equal(`${auth.origin}${auth.pathname}`, 'https://accounts.google.com/o/oauth2/v2/auth');
  assert.equal(auth.searchParams.get('client_id'), env.GOOGLE_CLIENT_ID);
  assert.equal(auth.searchParams.get('redirect_uri'), `${ORIGIN}/callback`);
  assert.equal(auth.searchParams.get('response_type'), 'code');
  assert.equal(
    auth.searchParams.get('scope'),
    'https://www.googleapis.com/auth/photospicker.mediaitems.readonly',
  );
  assert.equal(auth.searchParams.get('access_type'), 'offline');
  assert.equal(auth.searchParams.get('prompt'), 'consent');
  assert.equal(auth.searchParams.get('state'), session.sessionId);

  const callback = await call('GET', `/callback?state=${session.sessionId}&code=auth-code-1`);
  assert.equal(callback.status, 302);
  assertNoStore(callback);
  assert.equal(callback.headers.get('Location'), PICKER_URI);

  const tokenCall = fetchCalls[0];
  assert.equal(tokenCall.url, 'https://oauth2.googleapis.com/token');
  assert.equal(tokenCall.init.headers['Content-Type'], 'application/x-www-form-urlencoded');
  const tokenForm = new URLSearchParams(tokenCall.init.body);
  assert.equal(tokenForm.get('client_id'), env.GOOGLE_CLIENT_ID);
  assert.equal(tokenForm.get('client_secret'), CLIENT_SECRET);
  assert.equal(tokenForm.get('code'), 'auth-code-1');
  assert.equal(tokenForm.get('redirect_uri'), `${ORIGIN}/callback`);
  assert.equal(tokenForm.get('grant_type'), 'authorization_code');

  const pickerCall = fetchCalls[1];
  assert.equal(pickerCall.url, 'https://photospicker.googleapis.com/v1/sessions');
  assert.equal(pickerCall.init.method, 'POST');
  assert.equal(pickerCall.init.headers.Authorization, 'Bearer access-1');
  assert.equal(pickerCall.init.body, '{}');

  const readyRecord = env.SESSIONS.puts.at(-1);
  assert.equal(readyRecord.options.expirationTtl, 300);
  assert.equal(readyRecord.value.status, 'ready');

  const claim = await call('POST', '/claim', {
    sessionId: session.sessionId,
    claimSecret: session.claimSecret,
  });
  assert.equal(claim.status, 200);
  assertNoStore(claim);
  assert.deepEqual(await claim.json(), {
    status: 'ready',
    accessToken: 'access-1',
    refreshToken: 'refresh-1',
    expiresIn: 3599,
    pickerSession: { id: 'picker-session-1', pickerUri: PICKER_URI, mediaItemsSet: false },
  });
  assert.equal(await env.SESSIONS.get(session.sessionId), null);

  const secondClaim = await call('POST', '/claim', {
    sessionId: session.sessionId,
    claimSecret: session.claimSecret,
  });
  assert.equal(secondClaim.status, 404);

  const refresh = await call('POST', '/refresh', { refreshToken: 'refresh-1' });
  assert.equal(refresh.status, 200);
  assertNoStore(refresh);
  assert.deepEqual(await refresh.json(), { accessToken: 'access-2', expiresIn: 3599 });
  const refreshForm = new URLSearchParams(fetchCalls.at(-1).init.body);
  assert.equal(refreshForm.get('grant_type'), 'refresh_token');
  assert.equal(refreshForm.get('client_id'), env.GOOGLE_CLIENT_ID);
  assert.equal(refreshForm.get('client_secret'), CLIENT_SECRET);
  assert.equal(refreshForm.get('refresh_token'), 'refresh-1');
});

test('POST /claim rejects a wrong claimSecret with 403 and keeps the record', async () => {
  const session = await createSession();
  const response = await call('POST', '/claim', {
    sessionId: session.sessionId,
    claimSecret: 'f'.repeat(64),
  });
  assert.equal(response.status, 403);
  assertNoStore(response);
  const body = await response.json();
  assert.deepEqual(body, { error: 'Forbidden' });
  assert.notEqual(await env.SESSIONS.get(session.sessionId), null);
});

test('POST /claim returns 404 for unknown sessions and 400 for malformed input', async () => {
  let response = await call('POST', '/claim', {
    sessionId: 'a'.repeat(64),
    claimSecret: 'b'.repeat(64),
  });
  assert.equal(response.status, 404);

  response = await call('POST', '/claim', { sessionId: 'nope', claimSecret: 'b'.repeat(64) });
  assert.equal(response.status, 400);

  response = await call('POST', '/claim', 'not json');
  assert.equal(response.status, 400);
});

test('cancelled OAuth stores an error, renders a close-tab page, and claim reports it once', async () => {
  const session = await createSession();
  const callback = await call('GET', `/callback?state=${session.sessionId}&error=access_denied`);
  assert.equal(callback.status, 200);
  assertNoStore(callback);
  assert.match(callback.headers.get('Content-Type'), /text\/html/);
  const page = await callback.text();
  assert.match(page, /cancelled/i);
  assert.match(page, /close this tab/i);
  assert.equal(fetchCalls.length, 0);

  const errorRecord = env.SESSIONS.puts.at(-1);
  assert.equal(errorRecord.options.expirationTtl, 180);
  assert.equal(errorRecord.value.status, 'error');

  const claim = await call('POST', '/claim', {
    sessionId: session.sessionId,
    claimSecret: session.claimSecret,
  });
  assert.equal(claim.status, 200);
  assert.deepEqual(await claim.json(), { status: 'error', error: 'Sign-in was cancelled' });
  assert.equal(await env.SESSIONS.get(session.sessionId), null);

  const start = await call('GET', `/start?s=${session.sessionId}`);
  assert.equal(start.status, 404);
});

test('GET /start rejects malformed and unknown session ids', async () => {
  let response = await call('GET', '/start?s=not-hex');
  assert.equal(response.status, 404);
  assertNoStore(response);
  response = await call('GET', `/start?s=${'c'.repeat(64)}`);
  assert.equal(response.status, 404);
});

test('callback rejects a non-Google pickerUri without redirecting', async () => {
  const session = await createSession();
  fetchHandler = ({ url }) => {
    if (url === 'https://oauth2.googleapis.com/token') {
      return jsonResponse(200, { access_token: 'access-1', expires_in: 3599 });
    }
    return jsonResponse(200, { id: 'x', pickerUri: 'https://evil.example/google.com' });
  };
  const callback = await call('GET', `/callback?state=${session.sessionId}&code=c`);
  assert.equal(callback.status, 200);
  assert.equal(callback.headers.get('Location'), null);
  assert.equal(env.SESSIONS.puts.at(-1).value.status, 'error');
  assert.equal(JSON.stringify(env.SESSIONS.puts.at(-1).value).includes('access-1'), false);
});

test('POST /refresh maps invalid_grant to 401', async () => {
  fetchHandler = () =>
    jsonResponse(400, { error: 'invalid_grant', error_description: 'Token has been expired or revoked.' });
  const response = await call('POST', '/refresh', { refreshToken: 'revoked' });
  assert.equal(response.status, 401);
  assertNoStore(response);
  assert.deepEqual(await response.json(), { error: 'invalid_grant' });
});

test('POST /refresh hides other upstream failures behind a generic 502', async () => {
  fetchHandler = () => jsonResponse(500, { error: 'internal', detail: CLIENT_SECRET });
  const response = await call('POST', '/refresh', { refreshToken: 'refresh-1' });
  assert.equal(response.status, 502);
  const text = await response.text();
  assert.deepEqual(JSON.parse(text), { error: 'Token refresh failed' });
  assert.equal(text.includes(CLIENT_SECRET), false);
});

test('POST /refresh requires a non-empty refreshToken', async () => {
  const response = await call('POST', '/refresh', { refreshToken: '' });
  assert.equal(response.status, 400);
  assert.equal(fetchCalls.length, 0);
});

test('unknown routes and wrong methods return 404 and 405', async () => {
  assert.equal((await call('GET', '/nope')).status, 404);
  assert.equal((await call('GET', '/session')).status, 405);
});
