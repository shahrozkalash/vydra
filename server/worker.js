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
// ENTITLEMENT: isPassToken() is a STUB. Until M6 it accepts
// the app's documented stub token form so the two quota tiers
// can be exercised end to end. M6 replaces it with real
// verification of a store-signed entitlement token. Nothing in
// production should trust the stub.

const FREE_DAILY_LIMIT = 20;
const PASS_DAILY_LIMIT = 300;
const MODEL = 'gemini-2.5-flash';

const memoryQuota = new Map();

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function isPassToken(token) {
  // STUB (M6: verify a store-signed token here instead).
  return typeof token === 'string' && token.startsWith('stub-pass-');
}

async function quotaUsed(env, key) {
  if (env.QUOTA) {
    const raw = await env.QUOTA.get(key);
    return raw ? parseInt(raw, 10) || 0 : 0;
  }
  return memoryQuota.get(key) || 0;
}

async function quotaBump(env, key, used) {
  if (env.QUOTA) {
    await env.QUOTA.put(key, String(used + 1), {
      expirationTtl: 60 * 60 * 26,
    });
  } else {
    memoryQuota.set(key, used + 1);
  }
}

export default {
  async fetch(request, env) {
    if (request.method !== 'POST') {
      return json({ error: 'POST only.' }, 405);
    }
    let body;
    try {
      body = await request.json();
    } catch (e) {
      return json({ error: 'That request could not be read.' }, 400);
    }

    // Connection test from the app: no quota, no model call.
    if (body && body.ping === true) {
      return json({ reply: 'ready' });
    }

    const deviceId = String((body && body.deviceId) || '').slice(0, 128);
    if (!deviceId) {
      return json({ error: 'This device could not be identified.' }, 400);
    }
    const pass = isPassToken(body.entitlementToken);
    const limit = pass ? PASS_DAILY_LIMIT : FREE_DAILY_LIMIT;
    const day = new Date().toISOString().slice(0, 10);
    const quotaKey = 'q:' + deviceId + ':' + day;
    const used = await quotaUsed(env, quotaKey);
    if (used >= limit) {
      return json(
        {
          error: pass
            ? 'Today\'s Vydra AI chats are used up — the limit resets tomorrow.'
            : 'Today\'s free Vydra AI chats are used up — Vydra Pass raises the limit, or connect your own AI in the app.',
        },
        429
      );
    }

    const messages = Array.isArray(body.messages)
      ? body.messages.slice(-20)
      : [];
    const contents = messages.map((m) => ({
      role: m && m.role === 'model' ? 'model' : 'user',
      parts: [{ text: String((m && m.text) || '').slice(0, 8000) }],
    }));
    if (contents.length === 0) {
      return json({ error: 'Say something first, then send.' }, 400);
    }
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
        }
      );
    } catch (e) {
      return json({ error: 'Vydra AI is busy — try again in a moment.' }, 502);
    }
    if (!res.ok) {
      return json({ error: 'Vydra AI is busy — try again in a moment.' }, 502);
    }
    const data = await res.json();
    let reply = '';
    try {
      const parts = data.candidates[0].content.parts || [];
      reply = parts.map((p) => p.text || '').join('');
    } catch (e) {
      reply = '';
    }

    // Only successful chats count against the quota.
    await quotaBump(env, quotaKey, used);
    return json({ reply });
  },
};
