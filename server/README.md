# Vydra AI server

The small proxy behind **Vydra AI**, the app's built-in AI door
(M5 P6). It holds the Gemini API key as a server secret, forwards
chat requests from the app, and enforces a per-device daily quota
(small free tier, generous with Vydra Pass). The app never sees
the key — that is the whole point of this server existing.

**Status: code only — NOT deployed.** Deployment is an M6 step,
done together with the Play Store listing. No real key exists in
this repo, and none ever should be committed.

## What it is

`worker.js` — a single-file Cloudflare Worker (no framework
dependencies). One route:

- `POST /chat` with `{deviceId, entitlementToken?, system?, messages}`
  → `{reply}`. `messages` is `[{role: 'user'|'model', text}]`.
- `POST /chat` with `{ping: true}` → `{reply: 'ready'}` (the app's
  connection test; costs no quota, calls no model).

Behaviour:

- Quota identity is the app's device fingerprint. Limits:
  **20/day free, 300/day with a Pass token** (constants at the top
  of `worker.js`). Only successful chats count.
- With the `QUOTA` KV binding, counts persist per day (26 h TTL).
  Without it, an in-memory map is used — **development only**,
  counts reset when the worker instance recycles.
- `isPassToken()` is a **stub**: it accepts the app's documented
  stub token (`stub-pass-*`) so the tiers can be exercised end to
  end. M6 replaces it with verification of a store-signed
  entitlement token before any real user relies on it.
- Nothing is logged: no keys, no message content, no bodies.

## Deploy at M6

1. Create the free accounts: a Cloudflare account (Workers free
   tier) and a Google AI Studio API key for the server (a
   *separate* key from any personal one — this one is the
   product's).
2. Install Wrangler: `npm install -g wrangler`, then
   `wrangler login`.
3. From this folder: `wrangler init` is unnecessary — deploy the
   single file with:
   `wrangler deploy worker.js --name vydra-ai`
4. Create the quota store: `wrangler kv namespace create QUOTA`,
   and bind it as `QUOTA` in the worker's settings (dashboard or
   `wrangler.toml` `[[kv_namespaces]]`).
5. Set the secret (never a plain variable, never in the repo):
   `wrangler secret put GEMINI_API_KEY` and paste the server key.
6. Note the deployed URL, e.g.
   `https://vydra-ai.<your-account>.workers.dev`.
7. Put that URL in the app: set `kVydraAiEndpoint` in
   `app/lib/ai_config.dart`, bump the version, rebuild. The
   Connect AI panel's Vydra AI row then offers **Connect**, and
   the built-in door is live.
8. Before announcing: replace the `isPassToken` stub with real
   store-signed token verification, and re-check the quota limits
   against the Gemini free-tier/paid budget the Pass price has to
   carry.

## Costs

Cloudflare Workers' free tier covers this scale (100k
requests/day). The real cost driver is the Gemini key's usage,
bounded by the per-device quotas above — Pass subscriptions are
what fund it (see the product plan's premium section).
