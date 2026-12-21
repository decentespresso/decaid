# Decaid Google Photos relay

A Cloudflare Worker that lets the Decaid tablet start a Google Photos Picker
session with a single QR scan. The phone signs in to Google, lands directly in
the Google Photos picker, and the tablet claims the resulting tokens once.

## Flow

1. Tablet calls `POST /session` and shows `qrUrl` as a QR code. It keeps
   `claimSecret` private.
2. Phone opens `GET /start?s=<sessionId>`, which redirects to Google sign-in.
3. Google returns to `GET /callback`. The Worker exchanges the code, creates a
   Picker session, stores the result, and redirects the phone to `pickerUri`.
4. Tablet polls `POST /claim` with `{ sessionId, claimSecret }` every
   `pollIntervalSeconds`. A `202` means still pending. A `200` returns either
   the tokens and picker session or an error, and the record is deleted at once.
5. Tablet calls `POST /refresh` with `{ refreshToken }` when the access token
   expires. A `401 invalid_grant` means the user must sign in again.

`GET /health` reports whether the OAuth secrets are configured.

Only a SHA-256 hash of `claimSecret` is stored. Pending sessions expire after
10 minutes, ready sessions after 5 minutes, and error sessions after 3 minutes.
All responses carry `Cache-Control: no-store`.

## Setup

1. Create an OAuth client (type "Web application") in Google Cloud, enable the
   Photos Picker API, and add `https://<worker-host>/callback` as an authorized
   redirect URI.
2. Create the KV namespace and put its id in `wrangler.toml`:
   `npx wrangler kv namespace create SESSIONS`
3. Set the secrets:
   `npx wrangler secret put GOOGLE_CLIENT_ID`
   `npx wrangler secret put GOOGLE_CLIENT_SECRET`
4. Deploy: `npx wrangler deploy`

## Tests

```bash
node --test workers/google-photos-relay/test/index.test.js
```

The tests use an in-memory KV fake and a mocked `fetch`; they make no network
calls.
