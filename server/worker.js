// Vydra AI server — a small proxy (Cloudflare Worker-style,
// no framework dependencies). It holds the Gemini API key as a
// SERVER secret and forwards chat requests from the Vydra app,
// enforcing a per-device daily quota: small on the free tier,
// generous with Vydra Pass.
//
// PRIVACY RULES (do not weaken):
// - The Gemini key lives ONLY in the GEMINI_API_KEY secret.
//   It is never sent to the app and never logged.
// - Message content is forwarded, never stored, never logged.
//   This file contains no logging of request bodies at all.
//
// QUOTA: uses the QUOTA KV binding when bound (production).
// Without it, an in-memory map is used — DEVELOPMENT ONLY:
// worker instances are ephemeral, so counts reset whenever an
// instance recycles. Bind KV before real use (see README).
//
// ENTITLEMENT — FAIL CLOSED (fixed 2026-12-18): the old stub
// accepted any token starting with 'stub-pass-', so anyone who
// guessed that form got the 300/day Pass quota without paying
// — hiding the button is not authorization. Now a stub token
// counts ONLY when BOTH hold: the ALLOW_STUB_PASS_TOKENS env
// var is exactly 'true' (local dev only, never set it on a
// deployed worker) AND no QUOTA KV is bound (a bound KV means
// production, where stubs are always rejected). Every other
// request gets the free tier. M6 replaces this with real
// verification of a store-signed entitlement token.

const FREE_DAILY_LIMIT = 20;
const PASS_DAILY_LIMIT = 300;
// Per-connection ceiling (fixed 2026-12-18): deviceId is
// client-supplied, so rotating fake deviceIds used to mint
// unlimited free quota and spend the server Gemini key
// without bound. Every chat also counts against a daily cap
// for the connecting IP (hashed, never stored raw), set at
// one Pass allowance. Residual risk, M6: a determined
// attacker rotating IPs still needs Play Integrity /
// store-signed entitlement to fully close this, and a large
// shared NAT can hit the ceiling — revisit the number with
// real traffic before announcing.
const IP_DAILY_LIMIT = 300;
const MODEL = 'gemini-2.5-flash';
// Request-body ceiling (trust-boundary check 2026-12-18):
// the server must not accept anything — an unbounded JSON
// body was parsed whole before the message caps applied.
// Legit traffic is at most 20 messages x 8000 chars plus an
// 8000-char system string, so 256K chars is generous.
const MAX_BODY_CHARS = 262144;

const memoryQuota = new Map();

// Serializes the quota check-and-reserve critical section
// within this isolate (fixed 2026-12-18): without it, a
// parallel burst all read the same "used" count, all pass,
// and all write back used+1 — the daily limit was whatever
// the burst size was. Cross-isolate KV races remain possible
// (KV has no atomic increment); a Durable Object / D1 counter
// is the M6-grade fix if abuse shows up.
let quotaChain = Promise.resolve();
function withQuotaLock(fn) {
  const run = quotaChain.then(fn, fn);
  quotaChain = run.then(
    () => {},
    () => {}
  );
  return run;
}

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      'Content-Type': 'application/json',
      // Replies are private chat content: never cache them
      // (five-doors check 2026-12-18). No cookies are set.
      'Cache-Control': 'no-store',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

function isPassToken(token, env) {
  // Fail closed: no dev flag, no Pass. A bound QUOTA KV means
  // production, where stub tokens are rejected even if the
  // flag was set by mistake. (M6: verify a store-signed token
  // here instead, and delete the stub path entirely.)
  if (!env || env.ALLOW_STUB_PASS_TOKENS !== 'true') return false;
  if (env.QUOTA) return false;
  return typeof token === 'string' && token.startsWith('stub-pass-');
}

async function quotaUsed(env, key) {
  if (env.QUOTA) {
    const raw = await env.QUOTA.get(key);
    return raw ? parseInt(raw, 10) || 0 : 0;
  }
  return memoryQuota.get(key) || 0;
}

async function quotaSet(env, key, value) {
  if (env.QUOTA) {
    await env.QUOTA.put(key, String(value), {
      expirationTtl: 60 * 60 * 26,
    });
  } else {
    memoryQuota.set(key, value);
  }
}

async function ipQuotaKey(request, day) {
  const ip = request.headers.get('cf-connecting-ip');
  if (!ip) return null; // local dev: no Cloudflare edge header
  const digest = await crypto.subtle.digest(
    'SHA-256',
    new TextEncoder().encode(ip)
  );
  const hex = [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
  return 'qip:' + hex.slice(0, 32) + ':' + day;
}

export default {
  async fetch(request, env) {
    // One route only (audit 2026-12-21): POST /chat. Any other
    // path is not this API, whatever the method or body.
    let pathname = '';
    try {
      pathname = new URL(request.url).pathname;
    } catch (e) {
      pathname = '';
    }
    if (pathname !== '/chat') {
      return json({ error: 'Not found.' }, 404);
    }
    if (request.method !== 'POST') {
      return json({ error: 'POST only.' }, 405);
    }
    const contentType = request.headers.get('content-type') || '';
    if (!contentType.toLowerCase().includes('application/json')) {
      return json({ error: 'That request could not be read.' }, 415);
    }
    // Reject a declared-oversized body BEFORE reading it into
    // memory (audit 2026-12-21); the post-read length check
    // below still covers chunked / undeclared bodies.
    const declaredLength = Number(request.headers.get('content-length'));
    if (Number.isFinite(declaredLength) && declaredLength > MAX_BODY_CHARS) {
      return json({ error: 'That request is too large.' }, 413);
    }
    let body;
    try {
      const raw = await request.text();
      if (raw.length > MAX_BODY_CHARS) {
        return json({ error: 'That request is too large.' }, 413);
      }
      body = JSON.parse(raw);
    } catch (e) {
      return json({ error: 'That request could not be read.' }, 400);
    }
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return json({ error: 'That request could not be read.' }, 400);
    }

    // Connection test from the app: no quota, no model call.
    if (body && body.ping === true) {
      return json({ reply: 'ready' });
    }

    // The app sends a 64-char hex fingerprint. Anything with
    // other characters (e.g. ':' quota-key injection) or an
    // absurd length is not a device identity — reject it.
    // Note: deviceId stays client-supplied until M6 store
    // verification; the per-IP ceiling bounds minting abuse.
    const deviceId =
      typeof body.deviceId === 'string' ? body.deviceId : '';
    if (!/^[A-Za-z0-9._-]{4,128}$/.test(deviceId)) {
      return json({ error: 'This device could not be identified.' }, 400);
    }
    if (!env || !env.GEMINI_API_KEY) {
      // Misconfigured deploy fails closed, spends no quota.
      return json({ error: 'Vydra AI is busy — try again in a moment.' }, 502);
    }
    const pass = isPassToken(body.entitlementToken, env);
    const limit = pass ? PASS_DAILY_LIMIT : FREE_DAILY_LIMIT;
    const day = new Date().toISOString().slice(0, 10);
    const quotaKey = 'q:' + deviceId + ':' + day;
    const ipKey = await ipQuotaKey(request, day);

    const messages = Array.isArray(body.messages)
      ? body.messages.slice(-20)
      : [];
    const contents = messages.map((m) => ({
      role: m && m.role === 'model' ? 'model' : 'user',
      parts: [{ text: String((m && m.text) || '').slice(0, 8000) }],
    }));
    if (
      contents.length === 0 ||
      !contents.some((c) => c.parts[0].text.trim().length > 0)
    ) {
      // Empty/whitespace-only chats must not spend quota or a
      // model call.
      return json({ error: 'Say something first, then send.' }, 400);
    }

    // Reserve one chat against BOTH quotas before the model
    // call, serialized per isolate; refunded below if the
    // model call fails, so only successful chats count.
    const reservation = await withQuotaLock(async () => {
      const used = await quotaUsed(env, quotaKey);
      if (used >= limit) return { blocked: 'device' };
      let ipUsed = 0;
      if (ipKey) {
        ipUsed = await quotaUsed(env, ipKey);
        if (ipUsed >= IP_DAILY_LIMIT) return { blocked: 'ip' };
      }
      await quotaSet(env, quotaKey, used + 1);
      if (ipKey) await quotaSet(env, ipKey, ipUsed + 1);
      return { blocked: null };
    });
    if (reservation.blocked === 'device') {
      return json(
        {
          error: pass
            ? 'Today\'s Vydra AI chats are used up — the limit resets tomorrow.'
            : 'Today\'s free Vydra AI chats are used up — Vydra Pass raises the limit, or connect your own AI in the app.',
        },
        429
      );
    }
    if (reservation.blocked === 'ip') {
      return json(
        {
          error:
            'Today\'s Vydra AI chats from this connection are used up — the limit resets tomorrow, or connect your own AI in the app.',
        },
        429
      );
    }
    const refund = () =>
      withQuotaLock(async () => {
        const used = await quotaUsed(env, quotaKey);
        if (used > 0) await quotaSet(env, quotaKey, used - 1);
        if (ipKey) {
          const ipUsed = await quotaUsed(env, ipKey);
          if (ipUsed > 0) await quotaSet(env, ipKey, ipUsed - 1);
        }
      });
    const payload = {
      contents,
      generationConfig: { maxOutputTokens: 1200 },
    };
    if (typeof body.system === 'string' && body.system.length > 0) {
      payload.system_instruction = {
        parts: [{ text: body.system.slice(0, 8000) }],
      };
    }

    let res;
    try {
      res = await fetch(
        'https://generativelanguage.googleapis.com/v1beta/models/' +
          MODEL +
          ':generateContent',
        {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': env.GEMINI_API_KEY,
          },
          body: JSON.stringify(payload),
          // A hung upstream must not hold the reservation (or
          // the worker) forever; timeout refunds like a failure.
          signal: AbortSignal.timeout(30000),
        }
      );
    } catch (e) {
      await refund();
      return json({ error: 'Vydra AI is busy — try again in a moment.' }, 502);
    }
    if (!res.ok) {
      await refund();
      return json({ error: 'Vydra AI is busy — try again in a moment.' }, 502);
    }
    let reply = '';
    try {
      const data = await res.json();
      const parts = data.candidates[0].content.parts || [];
      reply = parts.map((p) => p.text || '').join('');
    } catch (e) {
      reply = '';
    }
    if (!reply.trim()) {
      // A 200 with no usable reply (non-JSON body, safety
      // block, empty candidates) is a failed chat, not a
      // successful one (audit 2026-12-21): refund instead of
      // burning quota, and never let a parse throw escape as
      // an unhandled 500.
      await refund();
      return json({ error: 'Vydra AI is busy — try again in a moment.' }, 502);
    }

    // The reservation stands: only successful chats count.
    return json({ reply });
  },
};
