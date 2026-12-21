// Fail-closed entitlement tests for worker.js.
// Run: node --test worker.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import worker from './worker.js';

// Mock the Gemini call: every chat succeeds.
globalThis.fetch = async () => ({
  ok: true,
  json: async () => ({
    candidates: [{ content: { parts: [{ text: 'ok' }] } }],
  }),
});

function chat(deviceId, entitlementToken) {
  return new Request('https://vydra-ai.test/chat', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      deviceId,
      entitlementToken,
      messages: [{ role: 'user', text: 'hi' }],
    }),
  });
}

async function useUpFreeQuota(deviceId, env) {
  for (let i = 0; i < 20; i++) {
    const res = await worker.fetch(chat(deviceId), env);
    assert.equal(res.status, 200, `free chat ${i + 1} should pass`);
  }
}

test('stub token gets NO Pass quota by default (the reel bug)', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  await useUpFreeQuota('dev-default', env);
  const res = await worker.fetch(chat('dev-default', 'stub-pass-anything'), env);
  assert.equal(res.status, 429);
  const body = await res.json();
  assert.match(body.error, /free Vydra AI chats/);
});

test('stub token works only with the explicit dev flag and no KV', async () => {
  const env = { GEMINI_API_KEY: 'test', ALLOW_STUB_PASS_TOKENS: 'true' };
  await useUpFreeQuota('dev-flag', env);
  const res = await worker.fetch(chat('dev-flag', 'stub-pass-v1'), env);
  assert.equal(res.status, 200);
});

test('bound QUOTA KV (production) rejects stubs even if flag is set', async () => {
  const env = {
    GEMINI_API_KEY: 'test',
    ALLOW_STUB_PASS_TOKENS: 'true',
    QUOTA: { get: async () => '20', put: async () => {} },
  };
  const res = await worker.fetch(chat('dev-prod', 'stub-pass-v1'), env);
  assert.equal(res.status, 429);
});

test('flag values other than exactly "true" do not open the stub', async () => {
  for (const v of ['1', 'TRUE', 'yes', true]) {
    const env = { GEMINI_API_KEY: 'test', ALLOW_STUB_PASS_TOKENS: v };
    await useUpFreeQuota('dev-flag-' + String(v), env);
    const res = await worker.fetch(
      chat('dev-flag-' + String(v), 'stub-pass-v1'),
      env
    );
    assert.equal(res.status, 429, `flag=${String(v)} must stay closed`);
  }
});

// --- Red-team additions 2026-12-18: quota identity abuse ---

function chatFrom(deviceId, ip) {
  return new Request('https://vydra-ai.test/chat', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'cf-connecting-ip': ip,
    },
    body: JSON.stringify({
      deviceId,
      messages: [{ role: 'user', text: 'hi' }],
    }),
  });
}

test('rotating fake deviceIds from one IP hits the per-IP ceiling', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  // 300 chats, each under a fresh deviceId: device quota never
  // binds, the IP ceiling must.
  for (let i = 0; i < 300; i++) {
    const res = await worker.fetch(chatFrom('rot-' + i, '203.0.113.7'), env);
    assert.equal(res.status, 200, `chat ${i + 1} should pass`);
  }
  const blocked = await worker.fetch(chatFrom('rot-301', '203.0.113.7'), env);
  assert.equal(blocked.status, 429);
  const body = await blocked.json();
  assert.match(body.error, /this connection/);
  // A different connection is unaffected.
  const other = await worker.fetch(chatFrom('rot-other', '203.0.113.8'), env);
  assert.equal(other.status, 200);
});

test('parallel burst cannot overshoot the device quota', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  const results = await Promise.all(
    Array.from({ length: 30 }, () => worker.fetch(chat('dev-burst'), env))
  );
  const ok = results.filter((r) => r.status === 200).length;
  const limited = results.filter((r) => r.status === 429).length;
  assert.equal(ok, 20);
  assert.equal(limited, 10);
});

test('failed model call refunds the reservation', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  const goodFetch = globalThis.fetch;
  globalThis.fetch = async () => ({ ok: false, json: async () => ({}) });
  try {
    for (let i = 0; i < 25; i++) {
      const res = await worker.fetch(chat('dev-refund'), env);
      assert.equal(res.status, 502);
    }
  } finally {
    globalThis.fetch = goodFetch;
  }
  // All 20 free chats are still there after 25 failures.
  await useUpFreeQuota('dev-refund', env);
  const res = await worker.fetch(chat('dev-refund'), env);
  assert.equal(res.status, 429);
});

test('missing server key fails closed without spending quota', async () => {
  const res = await worker.fetch(chat('dev-nokey'), {});
  assert.equal(res.status, 502);
  const env = { GEMINI_API_KEY: 'test' };
  await useUpFreeQuota('dev-nokey', env);
});

// --- Trust-boundary additions 2026-12-18: server validation ---

test('oversized body is rejected before parsing or quota', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  const res = await worker.fetch(
    new Request('https://vydra-ai.test/chat', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: 'dev-huge',
        messages: [{ role: 'user', text: 'x'.repeat(300000) }],
      }),
    }),
    env
  );
  assert.equal(res.status, 413);
  await useUpFreeQuota('dev-huge', env);
});

test('empty or whitespace-only messages spend no quota', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  for (const text of ['', '   ', '\n\t']) {
    const res = await worker.fetch(
      new Request('https://vydra-ai.test/chat', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          deviceId: 'dev-empty',
          messages: [{ role: 'user', text }],
        }),
      }),
      env
    );
    assert.equal(res.status, 400);
  }
  await useUpFreeQuota('dev-empty', env);
});

test('deviceId with quota-key injection characters is rejected', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  for (const deviceId of ['q:victim:2026-12-18', 'a b', 'x', '']) {
    const res = await worker.fetch(chat(deviceId), env);
    assert.equal(res.status, 400, `deviceId=${deviceId} must be rejected`);
  }
});

test('non-JSON content type and non-object bodies are rejected', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  const wrongType = await worker.fetch(
    new Request('https://vydra-ai.test/chat', {
      method: 'POST',
      headers: { 'Content-Type': 'text/plain' },
      body: JSON.stringify({
        deviceId: 'dev-type',
        messages: [{ role: 'user', text: 'hi' }],
      }),
    }),
    env
  );
  assert.equal(wrongType.status, 415);
  for (const raw of ['[]', '"hi"', '42', 'null']) {
    const res = await worker.fetch(
      new Request('https://vydra-ai.test/chat', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: raw,
      }),
      env
    );
    assert.equal(res.status, 400, `body=${raw} must be rejected`);
  }
});

// --- API-security audit additions 2026-12-21 ---

test('only POST /chat exists: other paths 404, GET /chat 405', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  for (const path of ['/', '/admin', '/chat/extra', '/v1/chat']) {
    const res = await worker.fetch(
      new Request('https://vydra-ai.test' + path, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ping: true }),
      }),
      env
    );
    assert.equal(res.status, 404, `path=${path} must 404`);
  }
  const get = await worker.fetch(
    new Request('https://vydra-ai.test/chat', { method: 'GET' }),
    env
  );
  assert.equal(get.status, 405);
});

test('declared-oversized Content-Length is rejected before quota', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  const res = await worker.fetch(
    new Request('https://vydra-ai.test/chat', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Content-Length': '999999999',
      },
      body: JSON.stringify({
        deviceId: 'dev-declared-huge',
        messages: [{ role: 'user', text: 'hi' }],
      }),
    }),
    env
  );
  assert.equal(res.status, 413);
  await useUpFreeQuota('dev-declared-huge', env);
});

test('non-JSON upstream reply refunds quota instead of throwing', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  const goodFetch = globalThis.fetch;
  globalThis.fetch = async () => ({
    ok: true,
    json: async () => {
      throw new SyntaxError('not json');
    },
  });
  try {
    for (let i = 0; i < 25; i++) {
      const res = await worker.fetch(chat('dev-nonjson'), env);
      assert.equal(res.status, 502);
    }
  } finally {
    globalThis.fetch = goodFetch;
  }
  await useUpFreeQuota('dev-nonjson', env);
});

test('empty upstream reply (no candidates) refunds quota', async () => {
  const env = { GEMINI_API_KEY: 'test' };
  const goodFetch = globalThis.fetch;
  globalThis.fetch = async () => ({
    ok: true,
    json: async () => ({ candidates: [] }),
  });
  try {
    for (let i = 0; i < 25; i++) {
      const res = await worker.fetch(chat('dev-emptyreply'), env);
      assert.equal(res.status, 502);
    }
  } finally {
    globalThis.fetch = goodFetch;
  }
  await useUpFreeQuota('dev-emptyreply', env);
});
