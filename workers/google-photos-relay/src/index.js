const GOOGLE_AUTH_URL = 'https://accounts.google.com/o/oauth2/v2/auth';
const GOOGLE_TOKEN_URL = 'https://oauth2.googleapis.com/token';
const PICKER_SESSIONS_URL = 'https://photospicker.googleapis.com/v1/sessions';
const PICKER_SCOPE = 'https://www.googleapis.com/auth/photospicker.mediaitems.readonly';

const PENDING_TTL_SECONDS = 600;
const READY_TTL_SECONDS = 300;
const ERROR_TTL_SECONDS = 180;
const POLL_INTERVAL_SECONDS = 2;
const MAX_JSON_BODY_BYTES = 8192;
const HEX_64 = /^[0-9a-f]{64}$/;

const BASE_HEADERS = {
  'Cache-Control': 'no-store',
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
};

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function json(status, body) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...BASE_HEADERS, 'Content-Type': 'application/json; charset=utf-8' },
  });
}

function redirect(location) {
  return new Response(null, { status: 302, headers: { ...BASE_HEADERS, Location: location } });
}

function html(status, title, message) {
  const page = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title}</title>
<style>
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;font-family:system-ui,-apple-system,sans-serif;background:#f6f4f1;color:#222}
main{max-width:28rem;padding:2rem;text-align:center}
h1{font-size:1.4rem;margin:0 0 .75rem}
p{margin:0;line-height:1.5;color:#555}
</style>
</head>
<body><main><h1>${title}</h1><p>${message}</p></main></body>
</html>`;
  return new Response(page, {
    status,
    headers: {
      ...BASE_HEADERS,
      'Content-Type': 'text/html; charset=utf-8',
      'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'",
    },
  });
}

function randomHex(byteCount) {
  const bytes = crypto.getRandomValues(new Uint8Array(byteCount));
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

async function sha256Hex(value) {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

function hexToBytes(hex) {
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

function constantTimeEqualHex(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || !HEX_64.test(a) || !HEX_64.test(b)) {
    return false;
  }
  const left = hexToBytes(a);
  const right = hexToBytes(b);
  let diff = 0;
  for (let i = 0; i < left.length; i++) {
    diff |= left[i] ^ right[i];
  }
  return diff === 0;
}

function isConfigured(env) {
  return Boolean(env.GOOGLE_CLIENT_ID && env.GOOGLE_CLIENT_SECRET);
}

async function readJsonBody(request) {
  const text = await request.text();
  if (text.length > MAX_JSON_BODY_BYTES) {
    throw new HttpError(413, 'Request body too large');
  }
  let body;
  try {
    body = JSON.parse(text);
  } catch {
    body = null;
  }
  if (!body || typeof body !== 'object' || Array.isArray(body)) {
    throw new HttpError(400, 'Invalid JSON body');
  }
  return body;
}

async function loadSession(env, sessionId) {
  if (typeof sessionId !== 'string' || !HEX_64.test(sessionId)) {
    return null;
  }
  const raw = await env.SESSIONS.get(sessionId);
  if (!raw) {
    return null;
  }
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

function putSession(env, sessionId, record, ttl) {
  return env.SESSIONS.put(sessionId, JSON.stringify(record), { expirationTtl: ttl });
}

async function postForm(url, params) {
  const response = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams(params).toString(),
  });
  let body = null;
  try {
    body = await response.json();
  } catch {
    body = null;
  }
  return { ok: response.ok, status: response.status, body };
}

function isAllowedPickerUri(value) {
  if (typeof value !== 'string') {
    return false;
  }
  let url;
  try {
    url = new URL(value);
  } catch {
    return false;
  }
  if (url.protocol !== 'https:' || url.username || url.password || url.port) {
    return false;
  }
  return url.hostname === 'photospicker.google.com' || url.hostname.endsWith('.google.com');
}

function handleHealth(env) {
  return json(200, { ok: true, configured: isConfigured(env) });
}

async function handleCreateSession(url, env) {
  const sessionId = randomHex(32);
  const claimSecret = randomHex(32);
  const claimSecretHash = await sha256Hex(claimSecret);
  await putSession(env, sessionId, { status: 'pending', claimSecretHash }, PENDING_TTL_SECONDS);
  return json(200, {
    sessionId,
    claimSecret,
    qrUrl: `${url.origin}/start?s=${sessionId}`,
    pollIntervalSeconds: POLL_INTERVAL_SECONDS,
    expiresInSeconds: PENDING_TTL_SECONDS,
  });
}

async function handleStart(url, env) {
  if (!isConfigured(env)) {
    return html(503, 'Not available', 'Google Photos sign-in is not configured yet.');
  }
  const sessionId = url.searchParams.get('s');
  const session = await loadSession(env, sessionId);
  if (!session || session.status !== 'pending') {
    return html(
      404,
      'Link expired',
      'This sign-in link has expired or was already used. Start again from Decaid.',
    );
  }
  const auth = new URL(GOOGLE_AUTH_URL);
  auth.search = new URLSearchParams({
    client_id: env.GOOGLE_CLIENT_ID,
    redirect_uri: `${url.origin}/callback`,
    response_type: 'code',
    scope: PICKER_SCOPE,
    access_type: 'offline',
    prompt: 'consent',
    state: sessionId,
  }).toString();
  return redirect(auth.toString());
}

async function failCallback(env, sessionId, session, error, title, message) {
  await putSession(
    env,
    sessionId,
    { status: 'error', claimSecretHash: session.claimSecretHash, error },
    ERROR_TTL_SECONDS,
  );
  return html(200, title, message);
}

async function handleCallback(url, env) {
  const sessionId = url.searchParams.get('state');
  const session = await loadSession(env, sessionId);
  if (!session || session.status !== 'pending') {
    return html(
      404,
      'Link expired',
      'This sign-in link has expired or was already used. Start again from Decaid.',
    );
  }

  const oauthError = url.searchParams.get('error');
  if (oauthError) {
    const safeMessage =
      oauthError === 'access_denied' ? 'Sign-in was cancelled' : 'Sign-in failed';
    return failCallback(
      env,
      sessionId,
      session,
      safeMessage,
      'Sign-in cancelled',
      'Google Photos sign-in was cancelled. You can close this tab.',
    );
  }

  const code = url.searchParams.get('code');
  if (!code || !isConfigured(env)) {
    return failCallback(
      env,
      sessionId,
      session,
      'Sign-in failed',
      'Sign-in failed',
      'Something went wrong signing in to Google Photos. You can close this tab and try again.',
    );
  }

  let token = null;
  try {
    token = await postForm(GOOGLE_TOKEN_URL, {
      client_id: env.GOOGLE_CLIENT_ID,
      client_secret: env.GOOGLE_CLIENT_SECRET,
      code,
      redirect_uri: `${url.origin}/callback`,
      grant_type: 'authorization_code',
    });
  } catch {
    token = null;
  }
  const accessToken = token?.body?.access_token;
  if (!token?.ok || typeof accessToken !== 'string' || !accessToken) {
    return failCallback(
      env,
      sessionId,
      session,
      'Token exchange failed',
      'Sign-in failed',
      'Something went wrong signing in to Google Photos. You can close this tab and try again.',
    );
  }

  let pickerSession = null;
  try {
    const pickerResponse = await fetch(PICKER_SESSIONS_URL, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: '{}',
    });
    if (pickerResponse.ok) {
      pickerSession = await pickerResponse.json();
    }
  } catch {
    pickerSession = null;
  }
  if (!pickerSession || !isAllowedPickerUri(pickerSession.pickerUri)) {
    return failCallback(
      env,
      sessionId,
      session,
      'Picker session failed',
      'Google Photos unavailable',
      'Google Photos could not open a picker. You can close this tab and try again.',
    );
  }

  await putSession(
    env,
    sessionId,
    {
      status: 'ready',
      claimSecretHash: session.claimSecretHash,
      accessToken,
      refreshToken:
        typeof token.body.refresh_token === 'string' ? token.body.refresh_token : null,
      expiresIn: typeof token.body.expires_in === 'number' ? token.body.expires_in : null,
      pickerSession,
    },
    READY_TTL_SECONDS,
  );
  return redirect(pickerSession.pickerUri);
}

async function handleClaim(request, env) {
  const { sessionId, claimSecret } = await readJsonBody(request);
  if (typeof sessionId !== 'string' || !HEX_64.test(sessionId)) {
    throw new HttpError(400, 'Invalid sessionId');
  }
  if (typeof claimSecret !== 'string' || !HEX_64.test(claimSecret)) {
    throw new HttpError(400, 'Invalid claimSecret');
  }
  const session = await loadSession(env, sessionId);
  if (!session) {
    return json(404, { error: 'Session not found or expired' });
  }
  const providedHash = await sha256Hex(claimSecret);
  if (!constantTimeEqualHex(providedHash, session.claimSecretHash)) {
    return json(403, { error: 'Forbidden' });
  }

  if (session.status === 'pending') {
    return json(202, { status: 'pending' });
  }
  if (session.status === 'ready') {
    await env.SESSIONS.delete(sessionId);
    return json(200, {
      status: 'ready',
      accessToken: session.accessToken,
      refreshToken: session.refreshToken,
      expiresIn: session.expiresIn,
      pickerSession: session.pickerSession,
    });
  }
  if (session.status === 'error') {
    await env.SESSIONS.delete(sessionId);
    return json(200, { status: 'error', error: session.error });
  }
  await env.SESSIONS.delete(sessionId);
  return json(404, { error: 'Session not found or expired' });
}

async function handleRefresh(request, env) {
  const { refreshToken } = await readJsonBody(request);
  if (typeof refreshToken !== 'string' || refreshToken.trim() === '') {
    throw new HttpError(400, 'Invalid refreshToken');
  }
  if (!isConfigured(env)) {
    return json(503, { error: 'Not configured' });
  }
  let result;
  try {
    result = await postForm(GOOGLE_TOKEN_URL, {
      grant_type: 'refresh_token',
      client_id: env.GOOGLE_CLIENT_ID,
      client_secret: env.GOOGLE_CLIENT_SECRET,
      refresh_token: refreshToken,
    });
  } catch {
    return json(502, { error: 'Token refresh failed' });
  }
  if (result.body?.error === 'invalid_grant') {
    return json(401, { error: 'invalid_grant' });
  }
  const accessToken = result.body?.access_token;
  if (!result.ok || typeof accessToken !== 'string' || !accessToken) {
    return json(502, { error: 'Token refresh failed' });
  }
  return json(200, {
    accessToken,
    expiresIn: typeof result.body.expires_in === 'number' ? result.body.expires_in : null,
  });
}

const ROUTES = {
  '/health': { GET: (request, url, env) => handleHealth(env) },
  '/session': { POST: (request, url, env) => handleCreateSession(url, env) },
  '/start': { GET: (request, url, env) => handleStart(url, env) },
  '/callback': { GET: (request, url, env) => handleCallback(url, env) },
  '/claim': { POST: (request, url, env) => handleClaim(request, env) },
  '/refresh': { POST: (request, url, env) => handleRefresh(request, env) },
};

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const route = ROUTES[url.pathname];
    if (!route) {
      return json(404, { error: 'Not found' });
    }
    const handler = route[request.method];
    if (!handler) {
      return json(405, { error: 'Method not allowed' });
    }
    try {
      return await handler(request, url, env);
    } catch (error) {
      if (error instanceof HttpError) {
        return json(error.status, { error: error.message });
      }
      return json(500, { error: 'Internal error' });
    }
  },
};
