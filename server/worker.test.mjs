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
